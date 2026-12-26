import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'dart:convert';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import '../../core/sha256_digest.dart';
import '../../iui_math_plot.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/chat_markdown.dart';
import '../actions/email_draft_controller.dart';
import '../actions/host_action_journal.dart';
import '../v081/delta_models_801.dart';
import 'iui_batch_action.dart';
import 'iui_table_tools.dart';
import '../../workspace_scope.dart';
import 'iui_revision.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';
import '../../core/moze_diagnostics_log.dart';

/// Category D: Office & Productivity
/// Email draft compare, File preview, Doc review with accept/reject, Editable spreadsheet
/// with formula engine, Meeting notes, Source cross-check matrix, Dynamic report, Batch preview.

class IuiEmailDraftView extends StatefulWidget {
  const IuiEmailDraftView({
    required this.spec,
    this.readOnly = false,
    this.emailHost,
    this.emailAdapter,
    this.storageKey = 'emailDraft',
    this.onSaveDraft,
    this.onRequestAssistant,
    super.key,
  });

  final Map<String, Object?> spec;
  final bool readOnly;
  final IuiBatchHost? emailHost;
  final MailTransportAdapter? emailAdapter;
  final String storageKey;
  final Future<bool> Function(Map<String, Object?> draft)? onSaveDraft;
  final void Function(String prompt)? onRequestAssistant;

  @override
  State<IuiEmailDraftView> createState() => _IuiEmailDraftViewState();
}

class _IuiEmailDraftViewState extends State<IuiEmailDraftView> {
  bool _showDiff = false;
  int _diffMode = 2;
  bool _savingDraft = false;
  bool? _draftSaved;
  bool _assistantRequested = false;
  bool _hydrating = false;
  bool _userTouched = false;

  EmailDraftController? _c;
  late final TextEditingController _toCtrl;
  late final TextEditingController _subCtrl;
  late final TextEditingController _bodyCtrl;

  @override
  void initState() {
    super.initState();
    final toInit = widget.spec['to'];
    _toCtrl = TextEditingController(text: toInit is List ? toInit.join(', ') : '${toInit ?? ''}');
    _subCtrl = TextEditingController(text: '${widget.spec['subject'] ?? ''}');
    _bodyCtrl = TextEditingController(text: '${widget.spec['body'] ?? widget.spec['after'] ?? ''}');
    final host = widget.emailHost;
    if (host != null && !widget.readOnly) {
      final c = EmailDraftController(
        host: host,
        storageKey: widget.storageKey,
        spec: widget.spec,
        adapter: widget.emailAdapter,
      );
      c.addListener(_onControllerChanged);
      _c = c;
      unawaited(c.init());
    }
  }

  void _onControllerChanged() {
    final c = _c;
    if (c == null || !mounted) return;
    if (!_userTouched || c.status == HostItemStatus.completed) {
      _hydrating = true;
      if (_toCtrl.text != c.draft.to.join(', ')) _toCtrl.text = c.draft.to.join(', ');
      if (_subCtrl.text != c.draft.subject) _subCtrl.text = c.draft.subject;
      if (_bodyCtrl.text != c.draft.body) _bodyCtrl.text = c.draft.body;
      _hydrating = false;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _c?.removeListener(_onControllerChanged);
    _c?.dispose();
    _toCtrl.dispose();
    _subCtrl.dispose();
    _bodyCtrl.dispose();
    super.dispose();
  }

  Future<void> _openSendConfirm() async {
    final c = _c;
    if (c == null || c.busy) return;
    final digestAtDialog = c.draft.digest;
    final accountAtDialog = c.draft.account;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(mozeT(d, 'Confirm email via adapter', '确认通过邮箱适配器发送？')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${mozeT(d, 'From', '发信账户')}: $accountAtDialog'),
              Text('${mozeT(d, 'To', '收件人')}: ${c.draft.to.join(', ')}'),
              Text('${mozeT(d, 'Subject', '主题')}: ${c.draft.subject}'),
              Text('${mozeT(d, 'Attachments', '附件')}: ${c.draft.attachments.length} 个'),
              const SizedBox(height: 8),
              Text(c.draft.body, style: IuiTokens.metaStyle(d)),
              const SizedBox(height: 8),
              Text('版本摘要 sha256:${digestAtDialog.substring(0, 12)}', style: IuiTokens.metaStyle(d)),
              Text('确认后若正文、收件人、账户或附件变化，本次确认自动失效。',
                  style: IuiTokens.metaStyle(d)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text(mozeT(d, 'Cancel', '取消'))),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(mozeT(d, 'Confirm send', '确认发送'))),
        ],
      ),
    );
    if (ok == true && mounted) {
      await c.confirmAndSend(digestAtDialog, accountAtDialog);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c != null) return _buildControlled(context, c);
    return _buildSimple(context);
  }

  Widget _buildControlled(BuildContext context, EmailDraftController c) {
    final readOnly = widget.readOnly;
    final acc = c.currentAccount;
    final atts = c.draft.attachments;
    (String, String)? statusTag;
    if (c.status == HostItemStatus.completed) {
      statusTag = (mozeT(context, 'Sent · verified readback', '已核实发出'), 'ok');
    } else if (c.status == HostItemStatus.failed || c.status == HostItemStatus.conflict) {
      statusTag = (mozeT(context, 'Not sent / failed', '未发出或失败'), 'error');
    } else if (c.status == HostItemStatus.unverified) {
      statusTag = (mozeT(context, 'Pending verification', '发送结果待核实'), 'warn');
    } else if (c.status == HostItemStatus.running) {
      statusTag = (mozeT(context, 'Sending…', '发送中…'), 'running');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IuiProvenanceCaption(mode: 'draft', extra: null),
        if (!readOnly)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (c.accounts.isNotEmpty)
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('${mozeT(context, "From", "发信账户")}:', style: IuiTokens.metaStyle(context)),
                      DropdownButton<String>(
                        isDense: true,
                        value: c.accounts.any((a) => a.address == c.draft.account) ? c.draft.account : null,
                        hint: Text(mozeT(context, 'Select account', '选择已配置邮箱账户'), style: IuiTokens.metaStyle(context)),
                        onChanged: (v) {
                          if (v != null) c.selectAccount(v);
                        },
                        items: [
                          for (final a in c.accounts)
                            DropdownMenuItem(value: a.address, child: Text('${a.address}${a.canSend ? '' : '（不可发信）'}', style: IuiTokens.bodyStyle(context).copyWith(fontSize: 13))),
                        ],
                      ),
                    ],
                  ),
                Text(
                  !c.accountQueryOk
                      ? '邮箱账户状态未核实：无法直接发信，可保存本机草稿或复制。'
                      : c.accounts.isEmpty
                          ? '当前未配置邮箱账户：仅可保存或复制草稿。'
                          : acc == null
                              ? '账户 ${c.draft.account.isEmpty ? '(未选择)' : c.draft.account} 不在已核实账户列表中，请重新选择账户并确认。'
                              : acc.canSend
                                  ? '已核实账户 ${acc.address} 发信服务器已配置。'
                                  : '该账户当前不可发信：${acc.sendingProblem.isEmpty ? "未配置发件服务器" : acc.sendingProblem}，仅可保存草稿。',
                  style: IuiTokens.metaStyle(context),
                ),
              ],
            ),
          )
        else if (iuiString(widget.spec['account'] ?? widget.spec['from']).isNotEmpty)
          Text('发信账户: ${iuiString(widget.spec['account'] ?? widget.spec['from'])}', style: IuiTokens.metaStyle(context)),
        if (readOnly)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('${mozeT(context, "To", "收件人")}: ${c.draft.to.join(', ')}', style: IuiTokens.metaStyle(context)),
          )
        else
          TextField(
            controller: _toCtrl,
            enabled: !c.busy,
            style: IuiTokens.metaStyle(context),
            decoration: const InputDecoration(labelText: '收件人（逗号分隔）', isDense: true),
            onChanged: (v) {
              if (_hydrating) return;
              _userTouched = true;
              c.editDraft(to: v);
            },
          ),
        if (!readOnly) const SizedBox(height: 12),
        if (readOnly)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Text(c.draft.subject, style: IuiTokens.subtitleStyle(context).copyWith(fontSize: 15.5)),
          )
        else
          TextField(
            controller: _subCtrl,
            enabled: !c.busy,
            style: IuiTokens.bodyStyle(context),
            decoration: const InputDecoration(labelText: '主题', isDense: true),
            onChanged: (v) {
              if (_hydrating) return;
              _userTouched = true;
              c.editDraft(subject: v);
            },
          ),
        const IuiDivider(height: 12),
        if (readOnly)
          MozeSelectableText(c.draft.body, style: IuiTokens.bodyStyle(context))
        else
          TextField(
            controller: _bodyCtrl,
            enabled: !c.busy,
            maxLines: 5,
            minLines: 2,
            style: IuiTokens.bodyStyle(context),
            decoration: const InputDecoration(labelText: '正文', border: OutlineInputBorder(), isDense: true),
            onChanged: (v) {
              if (_hydrating) return;
              _userTouched = true;
              c.editDraft(body: v);
            },
          ),
        if (atts.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '附件 ${atts.length} 个：${atts.map((a) => a['name'] ?? a['path'] ?? '').join('、')}',
              style: IuiTokens.metaStyle(context),
            ),
          ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: c.draft.fullTextForCopy())));
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                  SnackBar(
                    content: Text(mozeT(context, 'Full draft copied (not sent)', '已复制完整草稿（未发送邮件）')),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              icon: const AppIcon(Icons.copy, size: 15),
              label: Text(mozeT(context, 'Copy draft', '复制完整草稿')),
            ),
            if (!readOnly)
              TextButton.icon(
                onPressed: _savingDraft || c.busy
                    ? null
                    : () async {
                        setState(() => _savingDraft = true);
                        await c.saveLocalDraft();
                        if (mounted) {
                          setState(() {
                            _savingDraft = false;
                          });
                        }
                      },
                icon: const AppIcon(Icons.save_outlined, size: 15),
                label: Text(_savingDraft
                    ? mozeT(context, 'Saving…', '保存中…')
                    : mozeT(context, 'Save local draft', '保存本机草稿')),
              ),
            if (!readOnly && c.adapter != null)
              FilledButton.tonal(
                onPressed: c.busy ? null : _openSendConfirm,
                child: Text(mozeT(context, 'Confirm & send via adapter', '确认发送（适配器回读）')),
              ),
            if (!readOnly && c.adapter == null && widget.onRequestAssistant != null)
              TextButton(
                onPressed: c.busy
                    ? null
                    : () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (d) => AlertDialog(
                            title: Text(mozeT(d, 'Send draft request to chat assistant?', '把草稿请求交给当前聊天助手？')),
                            content: Text(mozeT(d,
                                'This only sends a chat request containing the full draft to the assistant. It is NOT a verified mailbox send; result stays pending until verified.',
                                '仅向当前聊天助手发送包含完整草稿的请求，不代表邮箱已发出；结果将保持待核实。')),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(d, false), child: Text(mozeT(d, 'Cancel', '取消'))),
                              FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(mozeT(d, 'Submit request', '提交请求'))),
                            ],
                          ),
                        );
                        if (ok == true && mounted) {
                          widget.onRequestAssistant!(
                            '请审阅并处理以下邮件草稿（未经用户确认邮箱回执前不得视为已发送）：${jsonEncode({'draft': c.draft.toJson(), 'digest': c.draft.digest})}',
                          );
                          setState(() => _assistantRequested = true);
                        }
                      },
                child: Text(mozeT(context, 'Hand to assistant', '交给助手处理（待核实）')),
              ),
            if (statusTag != null) IuiMetaTag(statusTag.$1, tone: statusTag.$2),
            if (c.status == HostItemStatus.pending)
              IuiMetaTag(
                  c.isCurrentDraftSavedLocally
                      ? mozeT(context, 'Local draft saved · Not sent', '本机草稿已保存 · 邮件未发送')
                      : mozeT(context, 'Draft not sent', '草稿未发送'),
                  tone: c.isCurrentDraftSavedLocally ? 'info' : 'neutral'),
            if (_assistantRequested && c.status != HostItemStatus.completed)
              IuiMetaTag(mozeT(context, 'Assistant request only · Unverified', '仅提交助手请求 · 邮箱回执待核实'), tone: 'warn'),
          ],
        ),
        if (c.message.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(c.message, style: IuiTokens.metaStyle(context)),
          ),
      ],
    );
  }

  Widget _buildSimple(BuildContext context) {
    final to = iuiString(widget.spec['to']);
    final subject = iuiString(widget.spec['subject']);
    final before = iuiString(widget.spec['before']);
    final body = iuiString(widget.spec['body'] ?? widget.spec['after']);
    final canSave = !widget.readOnly && widget.onSaveDraft != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IuiProvenanceCaption(mode: 'draft'),
        if (to.isNotEmpty)
          Text('${mozeT(context, "To", "收件人")}: $to', style: IuiTokens.metaStyle(context)),
        if (subject.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Text(subject, style: IuiTokens.subtitleStyle(context).copyWith(fontSize: 15.5)),
          ),
        const IuiDivider(height: 12),
        if (_showDiff && before.isNotEmpty)
          IuiRevision(
            before: before,
            after: body,
            mode: _diffMode,
            select: (m) => setState(() => _diffMode = m),
          )
        else
          MozeSelectableText(body, style: IuiTokens.bodyStyle(context)),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (before.isNotEmpty)
              IuiQuietChip(
                dense: true,
                label: _showDiff
                    ? mozeT(context, 'Final draft', '最终稿')
                    : mozeT(context, 'Compare edits', '对比修改'),
                selected: _showDiff,
                onTap: () => setState(() => _showDiff = !_showDiff),
              ),
            TextButton.icon(
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: body)));
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                  SnackBar(
                    content: Text(mozeT(context, 'Draft body copied (not sent)', '已复制草稿正文（未发送邮件）')),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              icon: const AppIcon(Icons.copy, size: 15),
              label: Text(mozeT(context, 'Copy body', '复制正文')),
            ),
            if (canSave && _draftSaved != true)
              TextButton.icon(
                onPressed: _savingDraft
                    ? null
                    : () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (d) => AlertDialog(
                            title: Text(mozeT(d, 'Save local email draft?', '保存本机邮件草稿？')),
                            content: Text('${mozeT(d, 'Draft is saved locally only and is NOT sent.', '草稿仅保存在本机，不会发送邮件。')}\n$to\n$subject'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(d, false), child: Text(mozeT(d, 'Cancel', '取消'))),
                              FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(mozeT(d, 'Save draft', '保存草稿'))),
                            ],
                          ),
                        );
                        if (ok == true && mounted) {
                          setState(() => _savingDraft = true);
                          var saved = false;
                          try {
                            saved = await widget.onSaveDraft!({'to': to, 'subject': subject, 'body': body});
                          } catch (_) {
                            saved = false;
                          }
                          if (mounted) {
                            setState(() {
                              _savingDraft = false;
                              _draftSaved = saved;
                            });
                          }
                        }
                      },
                icon: const AppIcon(Icons.save_outlined, size: 15),
                label: Text(_savingDraft ? mozeT(context, 'Saving…', '保存中…') : mozeT(context, 'Save draft locally', '保存本机草稿')),
              ),
            if (_draftSaved == true)
              IuiMetaTag(mozeT(context, 'Draft saved locally · Not sent', '草稿已保存在本机 · 邮件未发送'), tone: 'info')
            else if (_draftSaved == false)
              IuiMetaTag(mozeT(context, 'Draft save failed · Not sent', '草稿保存失败 · 邮件未发送'), tone: 'error')
            else
              IuiMetaTag(mozeT(context, 'Draft not sent', '草稿未发送'), tone: 'neutral'),
          ],
        ),
      ],
    );
  }
}

class IuiFilePreviewView extends StatelessWidget {
  const IuiFilePreviewView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final name = iuiString(spec['filename'] ?? spec['path'] ?? spec['title']);
    final meta = [
      iuiString(spec['mime'] ?? spec['format']),
      iuiString(spec['size']),
      iuiString(spec['updatedAt']),
    ].where((s) => s.isNotEmpty).join(' · ');
    final excerpt = iuiString(spec['excerpt'] ?? spec['content'] ?? spec['body']);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            AppIcon(Icons.description_outlined, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: IuiTokens.bodyStyle(context).copyWith(fontWeight: FontWeight.w600)),
                  if (meta.isNotEmpty) Text(meta, style: IuiTokens.metaStyle(context)),
                ],
              ),
            ),
          ],
        ),
        if (excerpt.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: IuiTokens.softSurface(scheme),
              borderRadius: BorderRadius.circular(IuiTokens.hairlineRadius),
            ),
            child: MozeSelectableText(excerpt, style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14)),
          ),
        ],
      ],
    );
  }
}

class IuiDocReviewView extends StatefulWidget {
  const IuiDocReviewView({
    required this.spec,
    this.readOnly = false,
    this.allowWorkspaceActions = false,
    this.reviewHost,
    this.contextKey = 'review',
    super.key,
  });

  final Map<String, Object?> spec;
  final bool readOnly;
  final bool allowWorkspaceActions;
  final IuiBatchHost? reviewHost;
  final String contextKey;

  @override
  State<IuiDocReviewView> createState() => _IuiDocReviewViewState();
}

class _IuiDocReviewViewState extends State<IuiDocReviewView> {
  final Map<int, bool> _decisions = {}; // true=accept, false=keep original

  IuiBatchHost get _host => widget.reviewHost ?? const ChannelIuiBatchHost();
  IuiBatchEnvironment _env =
      const IuiBatchEnvironment(supported: false, reason: '');
  String? _sourcePath;
  String? _sourceText;
  String? _sourceSha;
  int? _sourceSize;
  int? _sourceModified;
  bool _sourceLoading = false;
  String _sourceMessage = '';
  bool _savingCopy = false;
  bool? _copyOk;
  String _copyMessage = '';
  Map<String, Object?>? _copyReceipt;
  bool _opening = false;

  bool get _live => widget.allowWorkspaceActions && !widget.readOnly;
  String get _receiptStoreKey =>
      'iuiDocReview080${stableIuiHashHex(widget.contextKey)}';

  List<Map<String, Object?>> get _edits =>
      iuiMapList(widget.spec['edits'] ?? widget.spec['items'], stringKey: 'section');

  @override
  void initState() {
    super.initState();
    if (_live) unawaited(_initLive());
  }

  Future<void> _initLive() async {
    final env = await IuiBatchEnvironment.load(_host);
    if (!mounted) return;
    setState(() => _env = env);
    try {
      final saved = await _host.getWidgetState(_receiptStoreKey);
      if (saved != null && saved['path'] is String && mounted) {
        setState(() {
          _copyReceipt = saved;
          _copyMessage = '已从本机记录恢复最终副本信息（可再次核对/打开）';
          _copyOk = true;
        });
      }
    } catch (e, st) {
          mozeLog.warn('iui_office', 'caught exception in iui_office.setState', e, st);
        }
    final specPath = iuiString(widget.spec['path'] ?? widget.spec['file']);
    String? initial = _matchSpecSource(specPath, env);
    if (initial == null) {
      final name = specPath.isEmpty ? '' : specPath.split('/').last;
      if (name.isNotEmpty) {
        initial = _matchSpecSource(name, env);
      }
    }
    if (initial != null) await _bindSource(initial);
  }

  String? _matchSpecSource(String candidate, IuiBatchEnvironment env) {
    if (candidate.isEmpty || env.workspaceRoot == null) return null;
    final abs = candidate.startsWith('/') ? candidate : '${env.workspaceRoot}/$candidate';
    for (final f in env.files) {
      if (f.path == abs) return f.path;
    }
    final matches = [for (final f in env.files) if (f.name == candidate) f.path];
    return matches.length == 1 ? matches.first : null;
  }

  String _rel(String p) {
    final root = _env.workspaceRoot ?? '';
    return root.isNotEmpty && p.startsWith('$root/') ? p.substring(root.length + 1) : p;
  }

  Future<void> _bindSource(String? path) async {
    if (path == null) return;
    final entry = _env.findFile(path);
    if (entry == null) return;
    setState(() {
      _sourcePath = path;
      _sourceLoading = true;
      _sourceText = null;
      _sourceSha = null;
      _sourceMessage = '正在读取并校验源文件版本…';
    });
    try {
      final text = await _host.readFilePreview({
        'path': entry.path,
        if (_env.workspaceRoot != null) 'workspaceRoot': _env.workspaceRoot,
        'expectedSize': entry.size,
        'expectedModified': entry.modified,
      });
      if (text == null) throw StateError('empty');
      final sha = sha256HexOfString(text);
      if (!mounted || _sourcePath != path) return;
      setState(() {
        _sourceText = text;
        _sourceSize = entry.size;
        _sourceModified = entry.modified;
        _sourceSha = sha;
        _sourceLoading = false;
        _sourceMessage = '已读取源文件当前版本（大小、修改时间、内容摘要已核实）';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _sourceLoading = false;
        _sourceText = null;
        _sourceSha = null;
        _sourceMessage = '源文件读取失败或版本已变化，不能据此另存副本；请刷新。';
      });
    }
  }

  String _mergedText() {
    final parts = <String>[];
    for (var i = 0; i < _edits.length; i++) {
      final e = _edits[i];
      parts.add(_decisions[i] == true
          ? iuiString(e['after'])
          : iuiString(e['before']));
    }
    return parts.join('\n\n');
  }

  Future<void> _saveReviewedCopy() async {
    if (_savingCopy || widget.readOnly || !widget.allowWorkspaceActions || WorkspaceScope.switching) return;
    if (_sourcePath == null || _sourceText == null || _sourceSha == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(mozeT(context, 'Bind and verify a source file first.', '请先绑定并读取源文件。')),
      ));
      return;
    }
    setState(() {
      _savingCopy = true;
      _copyOk = null;
      _copyMessage = '正在复核源文件版本并另存副本…';
    });
    try {
      // Re-verify source version immediately before writing a copy.
      final expectedRoot = _env.workspaceRoot;
      final env = await IuiBatchEnvironment.load(_host);
      _env = env;
      if (!env.supported || env.workspaceRoot == null || env.workspaceRoot != expectedRoot || WorkspaceScope.switching) {
        throw StateError('workspace_not_writable');
      }
      final liveEntry = env.findFile(_sourcePath);
      if (liveEntry == null ||
          liveEntry.size != _sourceSize ||
          liveEntry.modified != _sourceModified) {
        throw StateError('source_version_changed');
      }
      final liveText = await _host.readFilePreview({
        'path': liveEntry.path,
        if (env.workspaceRoot != null) 'workspaceRoot': env.workspaceRoot,
        'expectedSize': liveEntry.size,
        'expectedModified': liveEntry.modified,
      });
      if (liveText == null || sha256HexOfString(liveText) != _sourceSha) {
        throw StateError('source_content_changed');
      }

      final merged = _mergedText();
      final digest = sha256HexOfString(merged);
      final srcName = liveEntry.name;
      final stem = srcName.contains('.')
          ? srcName.substring(0, srcName.lastIndexOf('.'))
          : srcName;
      final ext = srcName.toLowerCase().endsWith('.md') ? '.md' : '.txt';
      final cut = liveEntry.path.lastIndexOf('/');
      final dir = cut > 0 ? liveEntry.path.substring(0, cut) : env.workspaceRoot;
      final actionId = 'rv${digest.substring(0, 20)}${stableIuiHashHex('${liveEntry.path}|${liveEntry.modified}').substring(0, 8)}';
      final receipt = await _host.createWorkspaceFileText({
        'workspaceRoot': env.workspaceRoot,
        if (env.workspaceEpoch != null) 'workspaceEpoch': env.workspaceEpoch,
        if (dir != null) 'directory': dir,
        'fileName': '$stem-审阅$ext',
        'text': merged,
        'actionId': actionId,
      });
      final newPath = receipt['path'];
      if (newPath is! String || newPath.isEmpty || receipt['sha256'] != digest) {
        throw StateError('receipt_mismatch');
      }
      final back = await _host.readFilePreview({
        'path': newPath,
        if (env.workspaceRoot != null) 'workspaceRoot': env.workspaceRoot,
        if (receipt['size'] is num) 'expectedSize': receipt['size'],
        if (receipt['modified'] is num) 'expectedModified': receipt['modified'],
      });
      final okText = merged.length <= 19000
          ? back == merged
          : (back != null && back.startsWith(merged.substring(0, 19000)));
      if (!okText) throw StateError('copy_readback_mismatch');

      final record = <String, Object?>{
        'path': newPath,
        'name': receipt['name'] ?? '$stem-审阅$ext',
        'size': receipt['size'] ?? (utf8.encode(merged).length),
        'modified': receipt['modified'] ?? DateTime.now().millisecondsSinceEpoch,
        'sha256': digest,
        'savedAtMs': DateTime.now().millisecondsSinceEpoch,
        'device': '本机工作区',
        'sourcePath': liveEntry.path,
        'verifiedReadback': true,
      };
      try {
        await _host.saveWidgetState(_receiptStoreKey, record);
      } catch (e, st) {
          mozeLog.warn('iui_office', 'caught exception in iui_office.saveWidgetState', e, st);
        }
      if (!mounted) return;
      setState(() {
        _savingCopy = false;
        _copyOk = true;
        _copyMessage = '已另存副本并回读核实内容一致（未覆盖原文件）';
        _copyReceipt = record;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _savingCopy = false;
        _copyOk = false;
        _copyMessage = '源文件已修改或副本回读未通过：未标记完成。请刷新源文件后重新审阅。';
      });
    }
  }

  Future<void> _openPath(String path, {String label = '文件'}) async {
    if (_opening) return;
    setState(() => _opening = true);
    final ok = await _host.openWorkspaceFile({
      'path': path,
      if (_env.workspaceRoot != null) 'workspaceRoot': _env.workspaceRoot,
    });
    if (mounted) {
      setState(() => _opening = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(ok
            ? '已请求系统打开$label（以系统窗口为准）'
            : '$label打开请求失败，可复制路径手动定位'),
      ));
    }
  }

  String _formatTime(Object? ms) {
    if (ms is! num) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
    return '${d.month}-${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final edits = _edits;
    if (edits.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No suggested edits.', '暂无修改建议。'));
    }
    final accepted = _decisions.values.where((v) => v).length;
    final ok = IuiTokens.semanticInk(context, 'ok');
    final err = IuiTokens.semanticInk(context, 'error');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(
          mode: _live && _sourceSha != null ? 'real' : 'preview',
          extra: _live && _sourceSha != null
              ? mozeT(context, 'Verified source · Accepted $accepted/${edits.length}', '已核实源文件 · 已采纳 $accepted/${edits.length}')
              : mozeT(context, 'Accepted $accepted/${edits.length} (preview)', '已采纳 $accepted/${edits.length}（试算预览）'),
        ),
        if (_live) ...[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(mozeT(context, 'Source file', '审阅源文件'), style: IuiTokens.metaStyle(context)),
              DropdownButton<String>(
                isDense: true,
                value: _sourcePath != null && _env.findFile(_sourcePath) != null ? _sourcePath : null,
                hint: Text(mozeT(context, 'Select workspace file', '选择工作区文件'), style: IuiTokens.metaStyle(context)),
                onChanged: _sourceLoading ? null : (v) => _bindSource(v),
                items: [
                  for (final f in _env.files)
                    DropdownMenuItem(
                      value: f.path,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: Text(_rel(f.path), overflow: TextOverflow.ellipsis, style: IuiTokens.bodyStyle(context).copyWith(fontSize: 13)),
                      ),
                    ),
                ],
              ),
              TextButton(
                onPressed: _sourceLoading
                    ? null
                    : () async {
                        final env = await IuiBatchEnvironment.load(_host);
                        if (!mounted) return;
                        setState(() => _env = env);
                        await _bindSource(_sourcePath);
                      },
                child: Text(mozeT(context, 'Refresh', '刷新版本')),
              ),
              if (_sourcePath != null)
                TextButton(
                  onPressed: _opening ? null : () => _openPath(_sourcePath!, label: '原文件'),
                  child: const Text('打开原文件'),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              [
                if (_sourcePath != null) '路径：${_rel(_sourcePath!)}',
                if (_sourceSize != null) '${_sourceSize} B',
                if (_sourceModified != null) '版本 ${_formatTime(_sourceModified)}',
                if (_sourceSha != null) '摘要 sha256:${_sourceSha!.substring(0, 12)}',
                _sourceMessage,
              ].where((s) => s.isNotEmpty).join(' · '),
              style: IuiTokens.metaStyle(context),
            ),
          ),
          const IuiDivider(height: 10),
        ],
        for (var i = 0; i < edits.length; i++) ...[
          if (i > 0) const IuiDivider(height: 18),
          () {
            final e = edits[i];
            final decision = _decisions[i];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(iuiString(e['section']), style: IuiTokens.metaStyle(context).copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                IuiRevision(
                  before: iuiString(e['before']),
                  after: iuiString(e['after']),
                  mode: decision == true ? 0 : (decision == false ? 1 : 2),
                  select: (_) {},
                ),
                if (!widget.readOnly)
                  Wrap(
                    spacing: 6,
                    children: [
                      IuiQuietChip(
                        dense: true,
                        dotColor: ok,
                        strikeWhenUnselected: false,
                        label: mozeT(context, 'Accept', '采纳'),
                        selected: decision == true,
                        onTap: () => setState(() => _decisions[i] = true),
                      ),
                      IuiQuietChip(
                        dense: true,
                        dotColor: err,
                        strikeWhenUnselected: false,
                        label: mozeT(context, 'Keep original', '保留原文'),
                        selected: decision == false,
                        onTap: () => setState(() => _decisions[i] = false),
                      ),
                    ],
                  ),
              ],
            );
          }(),
        ],
        if (_live) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonal(
                onPressed: _savingCopy || _sourceLoading || (_live && !_env.supported) ? null : _saveReviewedCopy,
                child: Text(_savingCopy ? mozeT(context, 'Saving…', '另存与回读中…') : mozeT(context, 'Save accepted copy', '另存采纳副本')),
              ),
              if (_copyReceipt != null) ...[
                IuiMetaTag(
                  _copyOk == false ? '副本未确认' : '最终副本已回读核实',
                  tone: _copyOk == false ? 'error' : 'ok',
                ),
                TextButton(
                  onPressed: _opening ? null : () => _openPath('${_copyReceipt!['path']}', label: '副本'),
                  child: const Text('打开副本'),
                ),
              ],
            ],
          ),
          if (_copyMessage.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(_copyMessage, style: IuiTokens.metaStyle(context)),
            ),
          if (_copyReceipt != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '位置：${_rel('${_copyReceipt!['path']}')} · 设备：${_copyReceipt!['device']} · 版本 ${_formatTime(_copyReceipt!['modified'])} · sha256:${'${_copyReceipt!['sha256']}'.substring(0, 12)}',
                style: IuiTokens.metaStyle(context),
              ),
            ),
        ],
      ],
    );
  }
}

class IuiSpreadsheetView extends StatefulWidget {
  const IuiSpreadsheetView({
    required this.spec,
    this.readOnly = false,
    this.spreadsheetHost,
    this.allowWorkspaceExport = false,
    this.contextKey = 'sheet',
    super.key,
  });

  final Map<String, Object?> spec;
  final bool readOnly;
  final IuiBatchHost? spreadsheetHost;
  final bool allowWorkspaceExport;
  final String contextKey;

  @override
  State<IuiSpreadsheetView> createState() => _IuiSpreadsheetViewState();
}

class _IuiSpreadsheetViewState extends State<IuiSpreadsheetView> {
  late List<String> _cols;
  late List<List<String>> _rows;
  final Map<String, String> _draftEdits = {};
  late Set<int> _selectedCols;
  final TextEditingController _filterCtrl = TextEditingController();
  bool _showChart = false;
  bool _exporting = false;
  bool? _exportOk;
  String _exportMessage = '';
  Map<String, Object?>? _exportReceipt;

  IuiBatchHost get _host => widget.spreadsheetHost ?? const ChannelIuiBatchHost();

  bool get _canExport => widget.allowWorkspaceExport &&
      !widget.readOnly;

  @override
  void initState() {
    super.initState();
    _cols = (widget.spec['columns'] as List?)?.map((e) => '$e').toList() ?? [];
    _rows = [
      for (final r in (widget.spec['rows'] as List? ?? const []))
        if (r is List) r.map((c) => '$c').toList(),
    ];
    _selectedCols = {for (var i = 0; i < _cols.length; i++) i};
    if (widget.allowWorkspaceExport && !widget.readOnly) {
      unawaited(_restoreExportReceipt());
    }
  }

  Future<void> _restoreExportReceipt() async {
    try {
      final saved = await _host.getWidgetState('iuiCsv080${stableIuiHashHex(widget.contextKey)}');
      if (!mounted || saved == null || saved['path'] is! String) return;
      setState(() {
        _exportReceipt = Map<String, Object?>.from(saved);
        _exportOk = saved['verifiedReadback'] != false;
        _exportMessage = '已从本机记录恢复原导出成果（可点重新核对验证磁盘版本）';
      });
    } catch (e, st) {
          mozeLog.warn('iui_office', 'caught exception in iui_office.from', e, st);
        }
  }

  Future<void> _recheckExportReceipt() async {
    final r = _exportReceipt;
    if (r == null || _exporting) return;
    setState(() {
      _exporting = true;
      _exportOk = null;
      _exportMessage = '正在重新读取导出文件并核对内容…';
    });
    try {
      final env = await IuiBatchEnvironment.load(_host);
      if (!env.supported || WorkspaceScope.switching) throw StateError('env');
      final back = await _host.readFilePreview({
        'path': r['path'],
        if (env.workspaceRoot != null) 'workspaceRoot': env.workspaceRoot,
        if (r['size'] is num) 'expectedSize': r['size'],
        if (r['modified'] is num) 'expectedModified': r['modified'],
      });
      if (back == null || sha256HexOfString(back) != r['sha256']) throw StateError('hash');
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportOk = true;
          _exportMessage = '重新核对通过：文件存在且内容摘要与导出时一致';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportOk = false;
          _exportMessage = '原导出文件已移动、修改或不可访问，未标记为已核实';
        });
      }
    }
  }

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  String _rawCell(int r, int c) =>
      _draftEdits['$r:$c'] ?? (c < _rows[r].length ? _rows[r][c] : '');

  String _evalCell(String raw, int depth) {
    if (depth > 4 || !raw.trim().startsWith('=')) return raw;
    final expr = raw.trim().substring(1).trim();
    final rangeMatch = RegExp(r'^(SUM|AVG|MIN|MAX)\(([A-Z])(\d+):([A-Z])(\d+)\)$', caseSensitive: false)
        .firstMatch(expr);
    if (rangeMatch != null) {
      final fn = rangeMatch.group(1)!.toUpperCase();
      final c1 = rangeMatch.group(2)!.toUpperCase().codeUnitAt(0) - 65;
      final r1 = int.parse(rangeMatch.group(3)!) - 1;
      final c2 = rangeMatch.group(4)!.toUpperCase().codeUnitAt(0) - 65;
      final r2 = int.parse(rangeMatch.group(5)!) - 1;
      final nums = <double>[];
      for (var r = r1; r <= r2; r++) {
        for (var c = c1; c <= c2; c++) {
          if (r >= 0 && r < _rows.length && c >= 0 && c < _cols.length) {
            final d = double.tryParse(_evalCell(_rawCell(r, c), depth + 1));
            if (d != null) nums.add(d);
          }
        }
      }
      if (nums.isEmpty) return '0';
      final result = switch (fn) {
        'AVG' => nums.reduce((a, b) => a + b) / nums.length,
        'MIN' => nums.reduce((a, b) => a < b ? a : b),
        'MAX' => nums.reduce((a, b) => a > b ? a : b),
        _ => nums.reduce((a, b) => a + b),
      };
      return IuiFormat.number(result, grouping: false);
    }
    final replaced = expr.replaceAllMapped(RegExp(r'\b([A-Z])(\d+)\b', caseSensitive: false), (m) {
      final c = m.group(1)!.toUpperCase().codeUnitAt(0) - 65;
      final r = int.parse(m.group(2)!) - 1;
      if (r >= 0 && r < _rows.length && c >= 0 && c < _cols.length) {
        final v = _evalCell(_rawCell(r, c), depth + 1);
        return double.tryParse(v)?.toString() ?? '0';
      }
      return '0';
    });
    final v = evaluateMathExpression(replaced, const {});
    return v == null ? '#ERR' : IuiFormat.number(v, grouping: false);
  }

  String _displayCell(int r, int c) => _evalCell(_rawCell(r, c), 0);

  List<int> get _visibleRowIndices {
    final q = _filterCtrl.text.trim().toLowerCase();
    final indices = <int>[];
    for (var r = 0; r < _rows.length; r++) {
      if (q.isEmpty ||
          _selectedCols.any((c) => _displayCell(r, c).toLowerCase().contains(q))) {
        indices.add(r);
      }
    }
    return indices;
  }

  Future<void> _editCell(int r, int c) async {
    if (widget.readOnly) return;
    final ctrl = TextEditingController(text: _rawCell(r, c));
    final next = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('${String.fromCharCode(65 + c)}${r + 1}（草稿预览）'),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(mozeT(d, 'Cancel', '取消'))),
          FilledButton(onPressed: () => Navigator.pop(d, ctrl.text), child: Text(mozeT(d, 'Stage preview', '加入预览'))),
        ],
      ),
    );
    ctrl.dispose();
    if (next != null && mounted) {
      setState(() {
        if (next != (c < _rows[r].length ? _rows[r][c] : '')) {
          _draftEdits['$r:$c'] = next;
        } else {
          _draftEdits.remove('$r:$c');
        }
      });
    }
  }

  void _cleanSelectedColumns() {
    var changes = 0;
    for (final c in _selectedCols) {
      for (var r = 0; r < _rows.length; r++) {
        final raw = c < _rows[r].length ? _rows[r][c] : '';
        if (raw.trim().startsWith('=')) continue;
        final cleaned = cleanNumericLikeText(raw);
        if (cleaned != raw) {
          _draftEdits['$r:$c'] = cleaned;
          changes++;
        }
      }
    }
    setState(() {});
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(changes == 0 ? '所选列无需清洗的数值格式变更' : '已生成 $changes 处清洗预览，确认后才写入表格'),
    ));
  }

  String _colName(int c) => String.fromCharCode(65 + (c % 26));

  Future<void> _exportAndVerifyCsv() async {
    if (_exporting || widget.readOnly || !widget.allowWorkspaceExport || WorkspaceScope.switching) return;
    if (_exporting || !_canExport) return;
    if (_draftEdits.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('请先确认写入或放弃待写入变更后再导出。')));
      return;
    }
    final cols = _selectedCols.toList()..sort();
    final visible = _visibleRowIndices;
    final matrix = <List<String>>[
      [for (final c in cols) _cols[c]],
      for (final r in visible) [for (final c in cols) _displayCell(r, c)],
    ];
    final csv = buildCsv(matrix);
    final csvDigest = sha256HexOfString(csv);
    final baseRaw = iuiString(widget.spec['exportName'] ?? widget.spec['filename']);
    final cleanBase = baseRaw.replaceAll(RegExp(r'[^A-Za-z0-9_\u4e00-\u9fff-]'), '_');
    final base = cleanBase.isEmpty ? 'table-export' : cleanBase.replaceAll(RegExp(r'\.csv$', caseSensitive: false), '');
    setState(() {
      _exporting = true;
      _exportMessage = '正在原子导出并重新读取验证…';
      _exportOk = null;
    });
    try {
      final env = await IuiBatchEnvironment.load(_host);
      if (!env.supported || env.workspaceRoot == null || WorkspaceScope.switching) {
        throw StateError('workspace_not_writable');
      }
      final wsRoot = env.workspaceRoot;
      final epoch = env.workspaceEpoch;
      final actionId = 'csv${sha256HexOfString('$csvDigest|$wsRoot').substring(0, 24)}';
      final receipt = await _host.createWorkspaceFileText({
        'workspaceRoot': wsRoot,
        if (epoch != null) 'workspaceEpoch': epoch,
        'directory': wsRoot,
        'fileName': '$base.csv',
        'text': csv,
        'actionId': actionId,
      });
      final path = receipt['path'];
      if (path is! String || path.isEmpty || receipt['sha256'] != csvDigest) {
        throw StateError('export_receipt_invalid');
      }
      final reopened = await _host.readFilePreview({
        'path': path,
        if (wsRoot != null) 'workspaceRoot': wsRoot,
        if (receipt['size'] is num) 'expectedSize': receipt['size'],
        if (receipt['modified'] is num) 'expectedModified': receipt['modified'],
      });
      if (reopened == null) throw StateError('reopen_empty');
      final parsed = parseCsvTable(reopened);
      if (parsed.length != matrix.length) throw StateError('row_count_mismatch');
      for (var i = 0; i < matrix.length; i++) {
        if (parsed[i].length != matrix[i].length) throw StateError('col_count_mismatch');
        for (var j = 0; j < matrix[i].length; j++) {
          if (parsed[i][j] != matrix[i][j]) throw StateError('cell_mismatch');
        }
      }
      final record = <String, Object?>{
        'path': path,
        'name': path.split('/').last,
        'rows': matrix.length - 1,
        'cols': cols.length,
        'size': receipt['size'],
        'modified': receipt['modified'],
        'sha256': csvDigest,
        'device': '本机工作区',
        'savedAtMs': DateTime.now().millisecondsSinceEpoch,
        'verifiedReadback': true,
      };
      try {
        await _host.saveWidgetState('iuiCsv080${stableIuiHashHex(widget.contextKey)}', record);
      } catch (e, st) {
          mozeLog.warn('iui_office', 'caught exception in iui_office.stableIuiHashHex', e, st);
        }
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _exportOk = true;
        _exportMessage = '已导出并重新打开解析验证一致（${matrix.length - 1} 行 × ${cols.length} 列）';
        _exportReceipt = record;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _exportOk = false;
        _exportMessage = '导出或重新读取解析验证未通过，结果未确认。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_cols.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No spreadsheet columns.', '暂无表格列定义。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final visibleCols = [for (var c = 0; c < _cols.length; c++) if (_selectedCols.contains(c)) c];
    final visibleRows = _visibleRowIndices;

    // Chart numbers from first selected numeric column.
    var chartCol = visibleCols.isEmpty ? 0 : visibleCols.first;
    for (final c in visibleCols) {
      if (visibleRows.any((r) => double.tryParse(_displayCell(r, c)) != null)) {
        chartCol = c;
        break;
      }
    }
    final chartVals = [
      for (final r in visibleRows) double.tryParse(_displayCell(r, chartCol)) ?? 0.0,
    ];
    final maxVal = chartVals.fold<double>(0, (a, b) => b.abs() > a.abs() ? b.abs() : a);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(
          mode: 'preview',
          extra: mozeT(context, 'Showing ${visibleRows.length}/${_rows.length} rows · ${visibleCols.length}/${_cols.length} cols', '显示 ${visibleRows.length}/${_rows.length} 行 · 已选 ${visibleCols.length}/${_cols.length} 列'),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (var c = 0; c < _cols.length; c++)
              IuiQuietChip(
                dense: true,
                label: _cols[c],
                selected: _selectedCols.contains(c),
                onTap: widget.readOnly
                    ? null
                    : () {
                        setState(() {
                          if (_selectedCols.contains(c)) {
                            if (_selectedCols.length > 1) _selectedCols.remove(c);
                          } else {
                            _selectedCols.add(c);
                          }
                        });
                      },
              ),
          ],
        ),
        if (!widget.readOnly)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 170,
                  child: TextField(
                    controller: _filterCtrl,
                    style: IuiTokens.metaStyle(context),
                    decoration: InputDecoration(labelText: mozeT(context, 'Filter rows…', '筛选行…'), isDense: true),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                TextButton(
                  onPressed: _cleanSelectedColumns,
                  child: Text(mozeT(context, 'Clean selected', '清洗所选列')),
                ),
                TextButton(
                  onPressed: () => setState(() => _showChart = !_showChart),
                  child: Text(_showChart ? mozeT(context, 'Hide chart', '收起图表') : mozeT(context, 'Chart preview', '图表预览')),
                ),
              ],
            ),
          ),
        if (_draftEdits.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: IuiTokens.softSurface(scheme),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('待写入变更预览（${_draftEdits.length} 处）', style: IuiTokens.subtitleStyle(context)),
                for (final entry in _draftEdits.entries.take(6))
                  Builder(builder: (ctx) {
                    final parts = entry.key.split(':');
                    final r = int.parse(parts[0]);
                    final c = int.parse(parts[1]);
                    final oldRaw = c < _rows[r].length ? _rows[r][c] : '';
                    return Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '${_colName(c)}${r + 1}：$oldRaw → ${entry.value}（写入后预览值 ${_displayCell(r, c)}）',
                        style: IuiTokens.metaStyle(ctx),
                      ),
                    );
                  }),
                if (_draftEdits.length > 6)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('其余 ${_draftEdits.length - 6} 处也已暂存预览', style: IuiTokens.metaStyle(context)),
                  ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton.tonal(
                      onPressed: () => setState(() {
                        for (final e in _draftEdits.entries) {
                          final parts = e.key.split(':');
                          final r = int.parse(parts[0]);
                          final c = int.parse(parts[1]);
                          while (_rows[r].length <= c) {
                            _rows[r].add('');
                          }
                          _rows[r][c] = e.value;
                        }
                        _draftEdits.clear();
                      }),
                      child: const Text('确认写入表格'),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _draftEdits.clear()),
                      child: const Text('放弃未写入变更'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (_showChart && chartVals.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(mozeT(context, 'Chart preview: ${_cols[chartCol]}', '图表预览：${_cols[chartCol]}'), style: IuiTokens.metaStyle(context)),
                for (var i = 0; i < visibleRows.length && i < 12; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        SizedBox(width: 110, child: Text('行 ${visibleRows[i] + 1}: ${chartVals[i]}', overflow: TextOverflow.ellipsis, style: IuiTokens.metaStyle(context))),
                        Expanded(
                          child: LinearProgressIndicator(
                            value: maxVal == 0 ? 0 : (chartVals[i] < 0 ? 0 : chartVals[i] / maxVal),
                            minHeight: 8,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            horizontalMargin: 8,
            columnSpacing: 18,
            headingRowHeight: 36,
            dataRowMinHeight: 38,
            dataRowMaxHeight: 44,
            columns: [
              for (var c in visibleCols)
                DataColumn(
                  label: Text(
                    '${_colName(c)} · ${_cols[c]}',
                    style: IuiTokens.metaStyle(context, color: scheme.onSurface)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
            ],
            rows: [
              for (var r in visibleRows)
                DataRow(cells: [
                  for (var c in visibleCols)
                    DataCell(
                      Text(
                        _displayCell(r, c),
                        style: IuiTokens.bodyStyle(context).copyWith(
                          fontSize: 13.5,
                          color: _draftEdits.containsKey('$r:$c') ? scheme.primary : null,
                          fontFeatures: IuiTokens.tabular,
                        ),
                      ),
                      onTap: widget.readOnly ? null : () => unawaited(_editCell(r, c)),
                    ),
                ]),
            ],
          ),
        ),
        if (_canExport) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonal(
                onPressed: _exporting ? null : _exportAndVerifyCsv,
                child: Text(_exporting ? '导出与回读中…' : '导出 CSV 并回读验证'),
              ),
              if (_exportReceipt != null) ...[
                TextButton(
                  onPressed: _exporting ? null : _recheckExportReceipt,
                  child: const Text('重新核对'),
                ),
                TextButton(
                  onPressed: () async {
                    final ok = await _host.openWorkspaceFile({'path': _exportReceipt!['path']});
                    if (context.mounted) {
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                        content: Text(ok ? '已请求系统打开导出文件（以系统窗口为准）' : '系统打开请求失败'),
                      ));
                    }
                  },
                  child: const Text('打开导出文件'),
                ),
              ],
            ],
          ),
          if (_exportMessage.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_exportOk != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: IuiMetaTag(_exportOk! ? '导出已核实' : '导出未确认', tone: _exportOk! ? 'ok' : 'error'),
                    ),
                  Expanded(child: Text(_exportMessage, style: IuiTokens.metaStyle(context))),
                ],
              ),
            ),
          if (_exportReceipt != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '文件：${_exportReceipt!['name']} · sha256:${'${_exportReceipt!['sha256']}'.substring(0, 12)}',
                style: IuiTokens.metaStyle(context),
              ),
            ),
        ],
      ],
    );
  }
}

class IuiMeetingNotesView extends StatefulWidget {
  const IuiMeetingNotesView({required this.spec, this.readOnly = false, super.key});
  final Map<String, Object?> spec;
  final bool readOnly;

  @override
  State<IuiMeetingNotesView> createState() => _IuiMeetingNotesViewState();
}

class _IuiMeetingNotesViewState extends State<IuiMeetingNotesView> {
  final Set<int> _done = {};

  @override
  Widget build(BuildContext context) {
    final decisions = (widget.spec['decisions'] as List?)?.map((e) => '$e').toList() ?? const [];
    final actions = iuiMapList(widget.spec['actions'] ?? widget.spec['items'], stringKey: 'task');
    final scheme = Theme.of(context).colorScheme;
    final ok = IuiTokens.semanticInk(context, 'ok');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (decisions.isNotEmpty) ...[
          Text(mozeT(context, 'Key decisions', '决议'), style: IuiTokens.metaStyle(context).copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          for (final d in decisions)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text('· $d', style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14.5)),
            ),
        ],
        if (actions.isNotEmpty) ...[
          if (decisions.isNotEmpty) const IuiDivider(height: 16),
          Text(mozeT(context, 'Action items', '行动项'), style: IuiTokens.metaStyle(context).copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          for (var i = 0; i < actions.length; i++)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: widget.readOnly
                  ? null
                  : () => setState(() {
                        if (!_done.remove(i)) _done.add(i);
                      }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    AppIcon(
                      _done.contains(i) ? Icons.check_circle : Icons.radio_button_unchecked,
                      size: 18,
                      color: _done.contains(i) ? ok : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        iuiString(actions[i]['task'] ?? actions[i]['label']),
                        style: IuiTokens.bodyStyle(context).copyWith(
                          fontSize: 14.5,
                          decoration: _done.contains(i) ? TextDecoration.lineThrough : null,
                        ),
                      ),
                    ),
                    Text(
                      [iuiString(actions[i]['owner']), iuiString(actions[i]['due'])].where((s) => s.isNotEmpty).join(' · '),
                      style: IuiTokens.metaStyle(context),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class IuiSourceMatrixView extends StatelessWidget {
  const IuiSourceMatrixView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final sources = (spec['sources'] as List?)?.map((e) => '$e').toList() ?? const [];
    final claims = iuiMapList(spec['claims'] ?? spec['items'], stringKey: 'claim');
    if (sources.isEmpty || claims.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No source matrix data.', '暂无交叉核对数据。'));
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        horizontalMargin: 8,
        columnSpacing: 16,
        columns: [
          DataColumn(label: Text(mozeT(context, 'Claim', '论点'), style: IuiTokens.metaStyle(context))),
          for (final s in sources) DataColumn(label: Text(s, style: IuiTokens.metaStyle(context))),
        ],
        rows: [
          for (final c in claims)
            DataRow(cells: [
              DataCell(ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(iuiString(c['claim']), style: IuiTokens.bodyStyle(context).copyWith(fontSize: 13.5)),
              )),
              for (final s in sources)
                DataCell(() {
                  final raw = (c['states'] is Map ? (c['states'] as Map)[s] : null)?.toString() ?? '—';
                  final tone = switch (raw.toLowerCase()) {
                    'agree' || 'verified' || '✓' => 'ok',
                    'conflict' || 'dispute' || '✗' => 'error',
                    'partial' || '~' => 'warn',
                    _ => 'neutral',
                  };
                  return IuiMetaTag(raw, tone: tone);
                }()),
            ]),
        ],
      ),
    );
  }
}

class IuiReportView extends StatelessWidget {
  const IuiReportView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final summary = iuiString(spec['summary']);
    final kpis = iuiMapList(spec['metrics'] ?? spec['kpis'], stringKey: 'label');
    final sections = iuiMapList(spec['sections'], stringKey: 'heading');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(mode: iuiString(spec['mode']).isEmpty ? 'estimated' : iuiString(spec['mode'])),
        if (kpis.isNotEmpty)
          Wrap(
            spacing: 24,
            runSpacing: 12,
            children: [
              for (final k in kpis)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(iuiString(k['label']), style: IuiTokens.metaStyle(context)),
                    Text(iuiDisplayValue(k['value']), style: IuiTokens.heroNumberStyle(context).copyWith(fontSize: 22)),
                  ],
                ),
            ],
          ),
        if (summary.isNotEmpty) ...[
          if (kpis.isNotEmpty) const SizedBox(height: 12),
          ChatMarkdown(data: summary, allowExternalResources: false),
        ],
        for (final s in sections) ...[
          const IuiDivider(height: 20),
          Text(iuiString(s['heading']), style: IuiTokens.subtitleStyle(context)),
          const SizedBox(height: 4),
          ChatMarkdown(data: iuiString(s['body']), allowExternalResources: false),
        ],
      ],
    );
  }
}

class IuiBatchPreviewView extends StatefulWidget {
  const IuiBatchPreviewView({
    required this.spec,
    this.readOnly = false,
    this.allowFileExecution = false,
    this.batchHost,
    this.batchContextKey = 'preview',
    super.key,
  });

  final Map<String, Object?> spec;
  final bool readOnly;

  /// Only granted by a live local chat surface. Gallery, synthetic previews,
  /// boards and settled snapshots keep this false and never touch native files.
  final bool allowFileExecution;
  final IuiBatchHost? batchHost;
  final String batchContextKey;

  @override
  State<IuiBatchPreviewView> createState() => _IuiBatchPreviewViewState();
}

class _IuiBatchPreviewViewState extends State<IuiBatchPreviewView> {
  static const _executableStatuses = {
    HostItemStatus.pending,
    HostItemStatus.conflict,
    HostItemStatus.failed,
    HostItemStatus.cancelled,
  };
  static const _toggleableStatuses = {
    HostItemStatus.unbound,
    HostItemStatus.pending,
    HostItemStatus.conflict,
    HostItemStatus.failed,
    HostItemStatus.cancelled,
  };

  late final IuiBatchHost _host =
      widget.batchHost ?? const ChannelIuiBatchHost();
  HostActionJournal? _journal;
  IuiBatchFileAdapter? _adapter;
  IuiBatchEnvironment _env =
      const IuiBatchEnvironment(supported: false, reason: '');
  bool _bootstrapping = false;
  bool _verifying = false;
  String _operation = 'move';
  String? _targetDirectory;

  // Preview-only state used by gallery / read-only surfaces.
  final Set<int> _previewSelected = {};
  bool _previewCheckedNotice = false;

  @override
  void initState() {
    super.initState();
    final rawOp = iuiString(widget.spec['operation'] ?? widget.spec['action']);
    if (rawOp == 'move' || rawOp == 'trash' || rawOp == 'copy') _operation = rawOp;
    final items = _specItems;
    for (var i = 0; i < items.length; i++) {
      if (items[i]['selected'] != false) _previewSelected.add(i);
    }
    if (widget.allowFileExecution) unawaited(_bootstrap());
  }

  List<Map<String, Object?>> get _specItems =>
      iuiMapList(widget.spec['items'], stringKey: 'label');

  @override
  void didUpdateWidget(covariant IuiBatchPreviewView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.batchContextKey != widget.batchContextKey ||
        oldWidget.allowFileExecution != widget.allowFileExecution) {
      final old = _journal;
      if (old != null) {
        old.removeListener(_onJournalChange);
        if (!old.running) old.dispose();
      }
      _journal = null;
      _adapter = null;
      _env = const IuiBatchEnvironment(supported: false, reason: '');
      if (widget.allowFileExecution) unawaited(_bootstrap());
    }
  }

  @override
  void dispose() {
    final j = _journal;
    if (j != null) {
      j.removeListener(_onJournalChange);
      if (!j.running) j.dispose();
    }
    super.dispose();
  }

  void _onJournalChange() {
    if (mounted) setState(() {});
  }

  Future<void> _bootstrap() async {
    if (_bootstrapping) return;
    _bootstrapping = true;
    try {
      final storageKey = batchJournalStorageKey(widget.batchContextKey);
      final adapter = IuiBatchFileAdapter(
        environment: const IuiBatchEnvironment(supported: false, reason: ''),
        host: _host,
        extraScopeCheck: () async {
          if (WorkspaceScope.switching) {
            throw const HostActionFailure('workspace_changed', '正在切换工作区，批量整理已停止。',
                fatalBatch: true);
          }
        },
      );
      final journal = HostActionJournal(
        storageKey: storageKey,
        store: HostWidgetStateStore(_host),
        actionIdBuilder: (path, size, modified) =>
            fileBatchActionId(storageKey, path, size, modified),
        itemActionIdBuilder: (item) => fileBatchActionId(
          storageKey, item.sourcePath, item.expectedSize, item.expectedModified,
          operation: item.operation, directory: item.directory,
          workspaceRoot: _adapter?.environment.workspaceRoot,
          expectedSha256: item.expectedSha256,
          confirmationScope: item.confirmationScope,
        ),
        adapter: adapter,
      );
      _adapter = adapter;
      _journal = journal;
      journal.addListener(_onJournalChange);
      await journal.restore();
      await _refreshEnvironment(rebuildRows: true);
      if (mounted) await journal.reconcileUnverified();
    } finally {
      _bootstrapping = false;
    }
  }

  Future<void> _refreshEnvironment({required bool rebuildRows}) async {
    final fresh = await IuiBatchEnvironment.load(_host);
    if (!mounted) return;
    _env = fresh;
    _adapter?.environment = fresh;
    final folders = fresh.folders;
    final items0 = _specItems;
    if (folders.isNotEmpty) {
      final specTarget = iuiString(widget.spec['targetDir'] ??
          widget.spec['target'] ??
          widget.spec['directory']);
      String? nextTarget = _targetDirectory;
      if (nextTarget == null || !folders.contains(nextTarget)) {
        final sourceParents = <String>{};
        for (final item in items0) {
          final p = suggestBatchBinding(item, fresh.workspaceRoot, fresh.files);
          if (p != null && p.lastIndexOf('/') > 0) sourceParents.add(p.substring(0, p.lastIndexOf('/')));
        }
        nextTarget = folders.firstWhere(
            (d) => d != fresh.workspaceRoot && !sourceParents.contains(d),
            orElse: () => folders.first);
        if (specTarget.isNotEmpty) {
          final asAbs = specTarget.startsWith('/')
              ? specTarget
              : '${fresh.workspaceRoot}/$specTarget';
          if (folders.contains(asAbs)) nextTarget = asAbs;
        }
      }
      _targetDirectory = nextTarget;
    } else {
      _targetDirectory = null;
    }

    if (rebuildRows && _journal != null) {
      final journal = _journal!;
      final items = _specItems;
      final rows = <HostActionItem>[];
      for (var i = 0; i < items.length; i++) {
        final rowId = 'row-$i';
        HostActionItem? existing;
        for (final r in journal.items) {
          if (r.id == rowId) {
            existing = r;
            break;
          }
        }
        final hasTrackedSource = existing != null &&
            existing.sourcePath.isNotEmpty &&
            existing.status != HostItemStatus.unbound;
        final boundPath = hasTrackedSource
            ? existing.sourcePath
            : suggestBatchBinding(items[i], fresh.workspaceRoot, fresh.files);
        final file = fresh.findFile(boundPath);
        final chosenOperation = existing?.operation ?? _operation;
        final chosenDir = chosenOperation == 'trash'
            ? null
            : (_targetDirectory ?? fresh.workspaceRoot);
        if (existing != null &&
            (existing.sourcePath == (boundPath ?? '')) &&
            existing.status != HostItemStatus.unbound) {
          rows.add(existing.copyWith(
            label: file?.name ?? (existing.label.isNotEmpty ? existing.label : iuiString(items[i]['label'])),
            directory: chosenDir,
            clearDirectory: chosenDir == null,
          ));
          continue;
        }
        rows.add(HostActionItem(
          id: rowId,
          sourcePath: boundPath ?? '',
          label: file?.name ?? iuiString(items[i]['label']),
          expectedSize: file?.size ?? 0,
          expectedModified: file?.modified ?? 0,
          operation: chosenOperation,
          directory: chosenDir,
          status: boundPath != null
              ? HostItemStatus.pending
              : HostItemStatus.unbound,
          selected: existing?.selected ?? items[i]['selected'] != false,
        ));
      }
      journal.setItemsIfIdle(rows);
    }
    if (mounted) setState(() {});
  }

  Future<void> _manualRefreshAndVerify() async {
    if (_verifying || _journal?.running == true) return;
    setState(() => _verifying = true);
    try {
      await _refreshEnvironment(rebuildRows: true);
      await _journal?.reconcileUnverified();
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  String _opLabel(String op, BuildContext context) => switch (op) {
        'move' => mozeT(context, 'Move to folder', '移动到目录'),
        'copy' => mozeT(context, 'Copy to folder (no overwrite)', '复制到目录（同名不覆盖）'),
        'trash' => mozeT(context, 'Move to workspace Trash', '移入工作区回收站（可恢复）'),
        _ => op,
      };

  String _rel(String path) {
    final root = _env.workspaceRoot ?? '';
    if (root.isNotEmpty && path.startsWith('$root/')) return path.substring(root.length + 1);
    return path;
  }

  Future<void> _openConfirmDialog() async {
    final journal = _journal;
    if (journal == null || journal.running || widget.readOnly) return;
    // Refresh live versions first so the dialog shows the exact version user confirms.
    await _refreshEnvironment(rebuildRows: true);
    if (!mounted || journal.running) return;
    if (!_env.supported || _env.workspaceRoot == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(_env.reason.isEmpty
            ? mozeT(context, 'Execution is unavailable in this context.', '当前环境不支持真实执行。')
            : _env.reason),
      ));
      return;
    }
    if (_operation == 'move' && _targetDirectory != null) {
      final conflictsWithSameDir = journal.items.any((item) {
        if (!item.selected || !_executableStatuses.contains(item.status)) return false;
        final live = _env.findFile(item.sourcePath);
        if (live == null) return false;
        final cut = live.path.lastIndexOf('/');
        final parent = cut > 0 ? live.path.substring(0, cut) : '';
        return parent == _targetDirectory;
      });
      if (conflictsWithSameDir) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(mozeT(context,
              'Target folder is the same folder as some selected files. Choose another folder or Trash.',
              '目标目录与部分已选文件当前所在目录相同，请更换目标目录或选择回收站。')),
        ));
        return;
      }
    }
    if (_operation != 'trash' && _targetDirectory == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(mozeT(context, 'Choose an existing target folder first.', '请先选择目标目录。')),
      ));
      return;
    }
    final chosen = <HostActionItem>[];
    for (final item in journal.items) {
      if (!item.selected || item.skippedByUser || !_executableStatuses.contains(item.status)) continue;
      final live = _env.findFile(item.sourcePath);
      if (live == null) continue;
      final dir = _operation == 'trash' ? null : (_targetDirectory ?? _env.workspaceRoot);
      chosen.add(item.copyWith(
        operation: _operation,
        directory: dir,
        clearDirectory: dir == null,
        expectedSize: live.size,
        expectedModified: live.modified,
        label: live.name,
        selected: true,
      ));
    }
    if (chosen.isEmpty) return;
    final hashedChosen = <HostActionItem>[];
    try {
      for (final c in chosen) {
        final digest = await _host.hashWorkspaceFile({
          'workspaceRoot': _env.workspaceRoot,
          'path': c.sourcePath,
        });
        final sha = digest?['sha256'] as String?;
        if (sha == null || sha.isEmpty ||
            (digest?['size'] as num?)?.toInt() != c.expectedSize ||
            (digest?['modified'] as num?)?.toInt() != c.expectedModified) {
          throw StateError('hash_version_mismatch');
        }
        hashedChosen.add(c.copyWith(expectedSha256: sha));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(mozeT(context,
              'Could not verify source content digest. Nothing was executed.',
              '无法核实源文件内容摘要，未执行任何操作。')),
        ));
      }
      return;
    }
    if (!mounted || WorkspaceScope.switching) return;
    // ⑥ 变更预演：逐项确认（取消勾选绝不执行）、变更原因/前后片段/替代方案、
    // 过期或源文件变化使旧确认失效、trash 单独确认、只传勾选子集执行。
    final selectedIds = <String>{for (final c in hashedChosen) c.id};
    final draftCreatedAtMs = DateTime.now().millisecondsSinceEpoch;
    var specialConfirmed = _operation != 'trash';
    final result = await showDialog<List<HostActionItem>?>(
      context: context,
      builder: (d) => StatefulBuilder(builder: (d, setD) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final expired = nowMs - draftCreatedAtMs > 10 * 60 * 1000;
        final chosenNow = [
          for (final c in hashedChosen)
            if (selectedIds.contains(c.id)) c,
        ];
        final conflictedLabels = <String>[];
        for (final c in chosenNow) {
          final live = _env.findFile(c.sourcePath);
          if (live != null &&
              (live.size != c.expectedSize ||
                  live.modified != c.expectedModified)) {
            conflictedLabels.add(c.label);
          }
        }
        final sameDirConflicts = <String>[];
        if (_operation == 'move' && _targetDirectory != null) {
          for (final c in chosenNow) {
            final idx = c.sourcePath.lastIndexOf('/');
            final parent = idx > 0 ? c.sourcePath.substring(0, idx) : '';
            if (parent == _targetDirectory) sameDirConflicts.add(c.label);
          }
        }
        final String? blockReason = expired
            ? '草案已过期（超过 10 分钟），旧确认已失效：请点「重新预检」生成新草案。'
            : conflictedLabels.isNotEmpty
                ? '源文件已在预检后变化：${conflictedLabels.join('、')}（需重新预检）'
                : sameDirConflicts.isNotEmpty
                    ? '目标目录冲突：${sameDirConflicts.join('、')} 已在目标目录'
                    : chosenNow.isEmpty
                        ? '未勾选任何变更项，不会执行任何文件改动。'
                        : null;
        final zh = Localizations.localeOf(d).languageCode.startsWith('zh');
        final targetName = _operation == 'trash'
            ? (zh ? '工作区回收站（不承诺超出系统回收站范围的撤回）' : 'Workspace Trash')
            : (_targetDirectory == _env.workspaceRoot
                ? (zh ? '工作区根目录' : 'Workspace root')
                : _rel(_targetDirectory ?? _env.workspaceRoot ?? ''));
        return AlertDialog(
          title: Text(zh ? '变更预演 · 逐项核对' : 'Preview & confirm changes'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    zh
                        ? '已勾选 ${chosenNow.length} / ${hashedChosen.length} 项；取消勾选不会执行该项。同名自动另存新名，不覆盖已有文件。'
                        : '${chosenNow.length} of ${hashedChosen.length} selected. Unselected items are never executed; existing names are never overwritten.',
                    style: const TextStyle(fontSize: 13),
                  ),
                  if (conflictedLabels.isNotEmpty || expired || sameDirConflicts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        blockReason ?? '',
                        key: const ValueKey('preview-conflict-notice'),
                        style: TextStyle(
                            fontSize: 12, color: Theme.of(d).colorScheme.error),
                      ),
                    ),
                  const SizedBox(height: 8),
                  for (final c in hashedChosen)
                    CheckboxListTile(
                      key: ValueKey('preview-item-${c.id}'),
                      value: selectedIds.contains(c.id),
                      onChanged: (v) => setD(() {
                        if (v == true) {
                          selectedIds.add(c.id);
                        } else {
                          selectedIds.remove(c.id);
                        }
                      }),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(c.label, style: const TextStyle(fontSize: 13)),
                      subtitle: Text(
                        zh
                            ? '原因：${_opLabel(_operation, d)}；原位置 ${_rel(c.sourcePath)} → 目标：$targetName\n版本 ${c.expectedModified} · ${c.expectedSize} B；替代方案：取消勾选保留原位置'
                            : '${_opLabel(_operation, d)}: ${_rel(c.sourcePath)} -> $targetName\nExpected ${c.expectedModified} · ${c.expectedSize} B; alternative: uncheck to keep in place',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  if (_operation == 'trash') ...[
                    const Divider(height: 12),
                    CheckboxListTile(
                      key: const ValueKey('preview-special-trash-confirm'),
                      value: specialConfirmed,
                      onChanged: (v) => setD(() => specialConfirmed = v == true),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        zh
                            ? '单独确认移入回收站（取消勾选或关闭弹窗均不执行）'
                            : 'Separately confirm move to Trash',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    zh
                        ? '撤销范围：仅已核实完成且未被后续改动的项可在下方逐项撤销；丢回执未核实项不承诺撤销，需先查证。'
                        : 'Undo scope: only verified, unchanged items can be undone individually; unverified items must be reconciled first.',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, null),
              child: Text(mozeT(d, 'Cancel', '取消')),
            ),
            TextButton(
              key: const ValueKey('preview-repreview-btn'),
              onPressed: () {
                Navigator.pop(d, null);
                Future<void>.microtask(() => _openConfirmDialog());
              },
              child: Text(zh ? '重新预检' : 'Re-preview'),
            ),
            FilledButton(
              key: const ValueKey('preview-confirm-run-btn'),
              onPressed: (blockReason != null || !specialConfirmed)
                  ? null
                  : () => Navigator.pop(d, chosenNow),
              child: Text(mozeT(d, 'Confirm & run', '确认执行')),
            ),
          ],
        );
      }),
    );
    if (!mounted || result == null || result.isEmpty) return;
    await journal.confirmAndRun(result);
  }

  (String, String) _statusTag(HostItemStatus status, BuildContext context) =>
      switch (status) {
        HostItemStatus.unbound => (mozeT(context, 'Unbound', '未绑定文件'), 'neutral'),
        HostItemStatus.pending => (mozeT(context, 'Pending confirmation', '待确认'), 'info'),
        HostItemStatus.queued => (mozeT(context, 'Queued', '排队中'), 'running'),
        HostItemStatus.running => (mozeT(context, 'Running', '执行中'), 'running'),
        HostItemStatus.unverified => (mozeT(context, 'Unverified', '待核实'), 'warn'),
        HostItemStatus.conflict => (mozeT(context, 'Conflict paused', '冲突已暂停'), 'conflict'),
        HostItemStatus.completed => (mozeT(context, 'Completed · verified', '已完成（已核实）'), 'ok'),
        HostItemStatus.failed => (mozeT(context, 'Not executed · failed', '失败（已核实未改动）'), 'error'),
        HostItemStatus.cancelled => (mozeT(context, 'Cancelled', '已取消'), 'neutral'),
        HostItemStatus.undone => (mozeT(context, 'Undone', '已撤销'), 'neutral'),
      };

  @override
  Widget build(BuildContext context) {
    final items = _specItems;
    if (items.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No batch items.', '暂无批处理项。'));
    }
    if (!widget.allowFileExecution) return _buildPreviewOnly(context, items);
    final journal = _journal;
    if (journal == null || journal.items.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IuiProvenanceCaption(mode: 'preview', extra: mozeT(context, 'Loading workspace…', '正在读取工作区…')),
          const LinearProgressIndicator(minHeight: 2),
        ],
      );
    }

    final executableSelected = [
      for (final r in journal.items)
        if (r.selected && !r.skippedByUser && r.sourcePath.isNotEmpty && _executableStatuses.contains(r.status)) r,
    ];
    final hasUnverified = journal.items.any((r) => r.status == HostItemStatus.unverified);
    final completedItems = [
      for (final r in journal.items)
        if (r.status == HostItemStatus.completed) r,
    ];
    final running = journal.running;
    var failedCount = 0;
    var unverifiedCount = 0;
    var cancelledCount = 0;
    var undoneCount = 0;
    for (final r in journal.items) {
      switch (r.status) {
        case HostItemStatus.failed:
          failedCount++;
          break;
        case HostItemStatus.unverified:
          unverifiedCount++;
          break;
        case HostItemStatus.cancelled:
          cancelledCount++;
          break;
        case HostItemStatus.undone:
          undoneCount++;
          break;
        default:
          break;
      }
    }
    // 计划总项数以预检出的批次清单数（journal.items.length）为准：弹窗内取消或未勾选的项
    // 未进入 confirmAndRun（因此不在 journal 完成计数中），也必须计入已取消/未执行，绝不误报整批完成。
    final plannedTotal = journal.items.length;
    final otherTerminal = completedItems.length +
        failedCount +
        unverifiedCount +
        cancelledCount +
        undoneCount;
    final hasAttempted = otherTerminal > 0;
    final unexecutedCancelled = hasAttempted && (plannedTotal - otherTerminal) > 0
        ? (plannedTotal - otherTerminal)
        : 0;
    final displayCancelled = cancelledCount + unexecutedCancelled;
    final attemptedTotal = hasAttempted
        ? (plannedTotal >= otherTerminal ? plannedTotal : otherTerminal)
        : 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IuiProvenanceCaption(
              mode: _env.supported ? 'real' : 'preview',
              extra: _env.supported
                  ? mozeT(context, 'Verified results · ${completedItems.length} done, ${executableSelected.length} selected to run',
                        '已核实完成 ${completedItems.length} 项 · 待执行已选 ${executableSelected.length} 项')
                  : mozeT(context, 'Preview only · degraded', '已降级为仅预览'),
            ),
          ],
        ),
        if (hasAttempted && attemptedTotal > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  key: const ValueKey('batch-outcome-summary'),
                  describeBatchOutcome(
                    attempted: attemptedTotal,
                    completed: completedItems.length,
                    failed: failedCount,
                    unverified: unverifiedCount,
                    cancelled: displayCancelled,
                    undone: undoneCount,
                    zh: Localizations.localeOf(context).languageCode.startsWith('zh'),
                  ),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: (failedCount + unverifiedCount) > 0
                        ? Theme.of(context).colorScheme.error
                        : (completedItems.length >= attemptedTotal
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurface),
                  ),
                ),
                if (unverifiedCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      mozeT(context,
                          'Unverified (lost receipt) items are never auto-retried: use Verify / reconcile first.',
                          '含丢回执/待核实项：请先点「核对与刷新」查证，系统不会直接重试未核实项。'),
                      style: IuiTokens.metaStyle(context),
                    ),
                  ),
              ],
            ),
          ),
        if (_env.reason.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(_env.reason, style: IuiTokens.metaStyle(context)),
          ),
        if (_env.supported) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(mozeT(context, 'Action', '操作类型'), style: IuiTokens.metaStyle(context)),
                DropdownButton<String>(
                  isDense: true,
                  value: _operation,
                  onChanged: running || widget.readOnly
                      ? null
                      : (v) {
                          if (v == null) return;
                          setState(() {
                            _operation = v;
                            for (final r in journal.items) {
                              if (_executableStatuses.contains(r.status) || r.status == HostItemStatus.unbound) {
                                journal.replaceItem(r.id, r.copyWith(
                                  operation: v,
                                  directory: v == 'trash' ? null : _targetDirectory,
                                  clearDirectory: v == 'trash',
                                ));
                              }
                            }
                          });
                        },
                  items: [
                    for (final op in const ['move', 'copy', 'trash'])
                      DropdownMenuItem(value: op, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 200), child: Text(_opLabel(op, context), overflow: TextOverflow.ellipsis, style: IuiTokens.bodyStyle(context).copyWith(fontSize: 13)))),
                  ],
                ),
                if (_operation != 'trash') ...[
                  Text(mozeT(context, 'Target', '目标目录'), style: IuiTokens.metaStyle(context)),
                  DropdownButton<String>(
                    isDense: true,
                    value: _targetDirectory != null && _env.folders.contains(_targetDirectory)
                        ? _targetDirectory
                        : (_env.folders.isEmpty ? null : _env.folders.first),
                    onChanged: running || widget.readOnly
                        ? null
                        : (v) {
                            setState(() {
                              _targetDirectory = v;
                              for (final r in journal.items) {
                                if (_executableStatuses.contains(r.status) || r.status == HostItemStatus.unbound) {
                                  journal.replaceItem(r.id, r.copyWith(directory: v));
                                }
                              }
                            });
                          },
                    items: [
                      for (final dir in _env.folders)
                        DropdownMenuItem(value: dir, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 200), child: Text(dir == _env.workspaceRoot ? '工作区根目录' : _rel(dir), overflow: TextOverflow.ellipsis, style: IuiTokens.bodyStyle(context).copyWith(fontSize: 13)))),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
        for (var i = 0; i < journal.items.length && i < items.length; i++)
          _buildLiveRow(context, journal, journal.items[i], i),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!widget.readOnly && _env.supported)
              FilledButton.tonal(
                onPressed: running || executableSelected.isEmpty ? null : _openConfirmDialog,
                child: Text(running
                    ? mozeT(context, 'Running…', '执行中…')
                    : mozeT(context, 'Confirm & run (${executableSelected.length})', '确认执行 (${executableSelected.length})')),
              ),
            if (running)
              TextButton.icon(
                onPressed: journal.requestCancel,
                icon: const AppIcon(Icons.stop_circle_outlined, size: 15),
                label: Text(mozeT(context, 'Cancel remaining', '取消剩余项')),
              ),
            if (!running && !widget.readOnly && _env.supported)
              Builder(builder: (bctx) {
                final retryable = [
                  for (final r in journal.items)
                    if (r.status == HostItemStatus.failed) r,
                ];
                if (retryable.isEmpty) return const SizedBox.shrink();
                return TextButton(
                  onPressed: () {
                    for (final r in journal.items) {
                      journal.replaceItem(r.id, r.copyWith(selected: retryable.contains(r)));
                    }
                  },
                  child: Text(mozeT(bctx, 'Select only confirmed failures (${retryable.length})', '只选确定失败项 (${retryable.length})')),
                );
              }),
            if (!running && (hasUnverified || _env.supported))
              TextButton.icon(
                onPressed: _verifying ? null : _manualRefreshAndVerify,
                icon: const AppIcon(Icons.fact_check_outlined, size: 15),
                label: Text(_verifying
                    ? mozeT(context, 'Checking…', '核对中…')
                    : mozeT(context, 'Verify / reconcile', '核对与刷新')),
              ),
            if (completedItems.isNotEmpty && !widget.readOnly)
              for (final done in completedItems)
                TextButton(
                  onPressed: running
                      ? null
                      : () async {
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (d) => AlertDialog(
                              title: Text(mozeT(d, 'Undo completed item?', '撤销这项已完成的操作？')),
                              content: Text('${done.label}\n${mozeT(d, 'Undo is refused if the file changed since completion.', '若文件在完成后又被修改，将拒绝撤销。')}\n撤销范围：仅这一项已核实完成的本地改动，其余文件不受影响。'),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(d, false), child: Text(mozeT(d, 'Cancel', '取消'))),
                                FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(mozeT(d, 'Undo', '撤销'))),
                              ],
                            ),
                          );
                          if (ok == true) await journal.undoCompleted({done.id});
                        },
                  child: Text('${mozeT(context, 'Undo', '撤销')} ${done.label}'),
                ),
          ],
        ),
        if (journal.lastBatchMessage != null && journal.lastBatchMessage!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(journal.lastBatchMessage!, style: IuiTokens.metaStyle(context)),
          ),
      ],
    );
  }

  Widget _buildLiveRow(BuildContext context, HostActionJournal journal,
      HostActionItem item, int index) {
    final (tagText, tone) = item.skippedByUser
        ? (mozeT(context, 'Skipped this run', '本次跳过'), 'neutral')
        : _statusTag(item.status, context);
    final canToggle = !widget.readOnly &&
        !journal.running &&
        _toggleableStatuses.contains(item.status);
    final file = _env.findFile(item.sourcePath);
    String? verifiedPath;
    int? verifiedSize;
    if (item.status == HostItemStatus.completed) {
      final rp = item.receipt?['path'];
      if (rp is String) verifiedPath = rp;
      verifiedSize = (item.receipt?['size'] as num?)?.toInt();
    } else if (item.status == HostItemStatus.undone) {
      final up = item.undoReceipt?['path'];
      if (up is String) verifiedPath = up;
    }
    final versionLabel = verifiedPath != null
        ? '${verifiedSize ?? file?.size ?? ''} B · ${_rel(verifiedPath)}'
        : file != null
            ? '${file.size} B · ${_rel(file.path)}'
            : item.sourcePath.isNotEmpty
                ? _rel(item.sourcePath)
                : mozeT(context, 'Choose a workspace file to bind this row', '为该条目选择要绑定的工作区文件');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: item.selected && !item.skippedByUser && item.status != HostItemStatus.unbound,
            onChanged: canToggle
                ? (v) {
                    final nextSelected = v == true;
                    final nextStatus = item.status == HostItemStatus.cancelled && nextSelected
                        ? HostItemStatus.pending
                        : item.status;
                    journal.replaceItem(item.id, item.copyWith(
                      selected: nextSelected,
                      skippedByUser: false,
                      status: nextStatus,
                      message: item.skippedByUser ? '' : item.message,
                    ));
                  }
                : null,
            title: Text(file?.name ?? item.label, style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14.5)),
            subtitle: Text(versionLabel, style: IuiTokens.metaStyle(context)),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IuiMetaTag(tagText, tone: tone),
                if (!widget.readOnly && !journal.running &&
                    (item.status == HostItemStatus.pending ||
                        item.status == HostItemStatus.conflict ||
                        item.status == HostItemStatus.failed ||
                        item.status == HostItemStatus.cancelled ||
                        item.status == HostItemStatus.unbound) &&
                    _env.files.isNotEmpty)
                  DropdownButton<String?>(
                    isDense: true,
                    value: _env.findFile(item.sourcePath) != null ? item.sourcePath : null,
                    hint: Text(mozeT(context, 'Bind file…', '绑定文件…'), style: IuiTokens.metaStyle(context)),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(mozeT(context, 'Unbind / skip', '取消绑定（跳过）'), style: IuiTokens.metaStyle(context)),
                      ),
                      for (final f in _env.files)
                        DropdownMenuItem<String?>(
                          value: f.path,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 200),
                            child: Text(_rel(f.path), overflow: TextOverflow.ellipsis, style: IuiTokens.bodyStyle(context).copyWith(fontSize: 13)),
                          ),
                        ),
                    ],
                    onChanged: (path) {
                      final chosen = _env.findFile(path);
                      final nextStatus = path == null
                          ? HostItemStatus.unbound
                          : (item.status == HostItemStatus.conflict && item.sourcePath == path
                              ? item.status
                              : HostItemStatus.pending);
                      journal.replaceItem(item.id, item.copyWith(
                        sourcePath: path ?? '',
                        label: chosen?.name ?? item.label,
                        expectedSize: chosen?.size ?? item.expectedSize,
                        expectedModified: chosen?.modified ?? item.expectedModified,
                        status: nextStatus,
                        selected: path != null,
                        message: '',
                        clearErrorCode: true,
                      ));
                    },
                  ),
              ],
            ),
          ),
          if (item.message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(item.message, style: IuiTokens.metaStyle(context)),
            ),
        ],
      ),
    );
  }

  Widget _buildPreviewOnly(BuildContext context, List<Map<String, Object?>> items) {
    final reason = widget.readOnly
        ? mozeT(context, 'Read-only message · preview only', '只读消息 · 仅展示试算，不会修改文件')
        : mozeT(context, 'Preview environment · no file writes', '预览环境 · 不执行文件写操作');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(mode: 'preview', extra: reason),
        for (var i = 0; i < items.length; i++)
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: _previewSelected.contains(i),
            onChanged: widget.readOnly
                ? null
                : (v) => setState(() {
                      if (v == true) {
                        _previewSelected.add(i);
                      } else {
                        _previewSelected.remove(i);
                      }
                    }),
            title: Text(iuiString(items[i]['label']), style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14.5)),
            subtitle: iuiString(items[i]['detail']).isEmpty
                ? null
                : Text(iuiString(items[i]['detail']), style: IuiTokens.metaStyle(context)),
          ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IuiMetaTag(mozeT(context, 'Preview · no files modified', '试算预览 · 未执行文件修改'), tone: 'neutral'),
            if (!widget.readOnly)
              TextButton(
                onPressed: () {
                  setState(() => _previewCheckedNotice = true);
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                    content: Text(mozeT(context,
                        'Preview only: ${_previewSelected.length} item(s) selected. No files were changed.',
                        '仅预览已选 ${_previewSelected.length} 项，未修改任何文件。')),
                  ));
                },
                child: Text(mozeT(context, 'Preview selection (${_previewSelected.length})', '预览所选 (${_previewSelected.length})')),
              ),
          ],
        ),
        if (_previewCheckedNotice)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(mozeT(context, 'Selection updated locally for preview; no write action ran.',
                        '已在本地更新预览选择，未触发任何写操作。'),
                style: IuiTokens.metaStyle(context)),
          ),
      ],
    );
  }
}
