import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/segmented_control.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/moze_bridge.dart';
import 'mobile_access_badge.dart';
import 'moze_primitives.dart';
import 'moze_settings_layout.dart';
import 'moze_product_components.dart';

/// Independent of the one-shot foreground visit. Closing this panel does not
/// confer permission, and reopening it never restarts a paused grant.
class PhoneCollaborationPanel extends StatefulWidget {
  const PhoneCollaborationPanel(
      {required this.computer, required this.canStart, super.key});

  final Map<String, Object?> computer;
  final bool canStart;

  @override
  State<PhoneCollaborationPanel> createState() => _PanelState();
}

class _PanelState extends State<PhoneCollaborationPanel>
    with WidgetsBindingObserver {
  static const _allowed = {'chat', 'files', 'tasks', 'terminal'};
  final _selected = {'chat'};
  int _hours = 24;
  int _tick = 0;
  Timer? _refresh;
  bool _busy = false;
  bool _expanded = false;
  bool _loaded = false;
  bool _error = false;
  bool _notification = false;
  bool _paused = false;
  bool _manualPaused = false;
  bool _reopened = false;
  bool _online = false;
  DateTime? _end;
  Set<String> _granted = {};
  String get _id => widget.computer['id'] as String;
  String t(String en, String zh) => mozeT(context, en, zh);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_call());
  }

  @override
  void didUpdateWidget(PhoneCollaborationPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    const identity = ['id', 'deviceId', 'pairedAt'];
    if (identity
        .any((key) => oldWidget.computer[key] != widget.computer[key])) {
      _tick++;
      _refresh?.cancel();
      _manualPaused = _reopened = false;
      _error = _loaded = _expanded = _busy = false;
      _selected
        ..clear()
        ..add('chat');
      _hours = 24;
      _end = null;
      _granted = {};
      unawaited(_call());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _refresh?.cancel();
      _expanded = false;
    } else if (!_busy) {
      unawaited(_call());
    }
  }

  @override
  void dispose() {
    _tick++;
    _refresh?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _call(
      [String method = 'getPhoneCollaboration',
      bool? enable,
      bool manual = false]) async {
    if (_busy) return;
    final start = enable == true || method == 'resumePhoneCollaboration';
    if (start &&
        ((!manual && !widget.canStart) ||
            (!manual && _selected.isEmpty) ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed ||
            ModalRoute.of(context)?.isCurrent != true)) {
      return;
    }
    final update = method != 'getPhoneCollaboration';
    final ticket = ++_tick;
    final mac = _id;
    _refresh?.cancel();
    if (update) {
      setState(() {
        _busy = true;
        _error = false;
      });
    }
    try {
      final state = await mozeFrontendChannel
          .invokeMapMethod<Object?, Object?>(method, <String, Object?>{
        'id': mac,
        if (manual) 'manualOnly': true,
        if (start) 'deviceId': widget.computer['deviceId'],
        if (start) 'pairedAt': widget.computer['pairedAt'],
        if (enable != null) 'enabled': enable,
        if (enable == true) 'durationHours': _hours,
        if (enable == true) 'scopes': _selected.toList()..sort(),
      }).timeout(const Duration(seconds: 6));
      if (!mounted || ticket != _tick || mac != _id) return;
      if (state == null ||
          state['peerId'] != mac ||
          state['enabled'] is! bool ||
          state['paused'] is! bool ||
          state['running'] is! bool ||
          state['online'] is! bool ||
          state['scopes'] is! List ||
          state['expiresAt'] is! int) {
        throw const FormatException();
      }
      final enabled = state['enabled'] as bool;
      final scopes = (state['scopes'] as List).cast<String>();
      final end =
          DateTime.fromMillisecondsSinceEpoch(state['expiresAt'] as int);
      final running = state['running'] == true;
      final paused = state['paused'] == true;
      if (scopes.toSet().length != scopes.length ||
          !_allowed.containsAll(scopes) ||
          enabled != scopes.isNotEmpty ||
          enabled != (running != paused) ||
          (!running && state['online'] == true) ||
          (enabled && !end.isAfter(DateTime.now())) ||
          (!enabled && (running || paused))) {
        throw const FormatException();
      }
      setState(() {
        _loaded = true;
        _error = false;
        _manualPaused = state['manualPaused'] == true;
        _reopened = manual && !_manualPaused || _reopened && !_manualPaused;
        _paused = paused;
        _online = state['online'] == true;
        _end = enabled ? end : null;
        _granted = scopes.toSet();
        if (update || enabled) _expanded = false;
      });
    } catch (e) {
      if (!mounted || ticket != _tick) return;
      setState(() {
        _error = true;
        _notification =
            e is PlatformException && e.code == 'phone_grant_notification';
      });
    } finally {
      if (mounted && ticket == _tick) {
        if (update) setState(() => _busy = false);
        if (!_error && _end != null) {
          _refresh =
              Timer(const Duration(seconds: 6), () => unawaited(_call()));
        }
      }
    }
  }

  String _label(String scope) => switch (scope) {
        'chat' => t('Chats, assistants, drafts and sending', '会话、助手、草稿及发送'),
        'files' => t('Read and add workspace files', '读取及新增工作区文件'),
        'tasks' => t('Task titles and status', '任务标题和状态'),
        'terminal' => t('Terminal output · read only', '终端输出 · 只读'),
        _ => throw StateError('Unsupported scope'),
      };

  @override
  Widget build(BuildContext context) {
    final active = _end != null;
    final expires = _end;
    final dates = MaterialLocalizations.of(context);
    final status = _paused
        ? t('Paused', '已暂停')
        : (_online
            ? t('Connected', '已连接')
            : t('Waiting for Wi-Fi and Mac', '等待 Wi-Fi 和电脑连接'));
    final label = (widget.computer['label'] ??
            widget.computer['serverName'] ??
            'Mac')
        .toString()
        .replaceAll(
            RegExp(
                r'[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]'),
            ' ')
        .trim();
    final scheme = Theme.of(context).colorScheme;
    final card = context.raisedSurfaceLevel;
    final scopeText = AppTextStyle.subheadline.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      MozeSectionHeader(t('Device access', '设备授权'), divider: true),
      Material(
        key: const ValueKey('mobile-grant-card'),
        color: card.colorOf(scheme),
        shape: AppShape.lg,
        child: SurfaceScope(
          level: card,
          child: Padding(
            padding: const EdgeInsets.all(MozeStyle.inset),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!_error && _manualPaused) ...[
                    Text(t(
                        'Privacy pause is on. Clear pending one-time requests before opening a new visit.',
                        '隐私暂停中。恢复单次请求会清空此前待确认的请求。')),
                    Text(label, style: MozeStyle.title(context)),
                    MozeActionRow(children: [
                      OutlinedButton(
                          key: const ValueKey('grant-unfreeze'),
                          onPressed: _busy
                              ? null
                              : () =>
                                  _call('resumePhoneCollaboration', null, true),
                          child: Text(
                              t('Clear and allow new requests', '清空并恢复单次请求'))),
                    ]),
                  ] else if (_reopened)
                    Text(t('Reopen the phone relay to review new requests.',
                        '请重新进入手机协同，接收新请求。')),
                  if (_error) ...[
                    Text(_notification
                        ? t('Unlock the phone and allow Moze notifications in system settings.',
                            '请解锁手机，在系统设置中允许 Moze 协同通知。')
                        : t('Access status unavailable. Check before trying again.',
                            '授权状态待核实，请刷新。')),
                    MozeActionRow(children: [
                      TextButton(
                          onPressed: _busy ? null : () => _call(),
                          child: Text(t('Refresh', '刷新'))),
                      if (!active)
                        TextButton(
                            onPressed: _busy
                                ? null
                                : () => _call('setPhoneCollaboration', false),
                            child: Text(t('Revoke locally', '在手机撤销授权'))),
                    ]),
                  ] else if (!_loaded)
                    Text(t('Checking device access…', '正在核对授权…')),
                  if (active && expires != null) ...[
                    if (!_error) ...[
                      MozeAccessBadge(status,
                          key: const ValueKey('mobile-grant-state'),
                          icon: _paused
                              ? Icons.pause_circle_outline
                              : _online
                                  ? Icons.check_circle_outline
                                  : Icons.wifi_find_outlined,
                          tone: _paused
                              ? MozeTone.attention
                              : _online
                                  ? MozeTone.active
                                  : MozeTone.neutral),
                      const SizedBox(height: MozeStyle.gap),
                    ],
                    Text(label, style: MozeStyle.title(context)),
                    const SizedBox(height: MozeStyle.gap),
                    for (final scope in _allowed.where(_granted.contains))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsetsDirectional.only(
                                    end: 8, top: 2),
                                child: Icon(Icons.check_rounded,
                                    size: 16, color: scheme.onSurfaceVariant),
                              ),
                              Expanded(
                                  child: Text(_label(scope), style: scopeText)),
                            ]),
                      ),
                    const SizedBox(height: MozeStyle.gap),
                    Text(
                        '${t('Expires', '到期时间')} ${dates.formatMediumDate(expires)} ${dates.formatTimeOfDay(TimeOfDay.fromDateTime(expires))}',
                        style: MozeStyle.time(context)),
                    const SizedBox(height: MozeStyle.gap),
                    MozeActionRow(children: [
                      if (_paused)
                        OutlinedButton(
                            key: const ValueKey('grant-resume'),
                            onPressed: _busy || !widget.canStart || _error
                                ? null
                                : () => _call('resumePhoneCollaboration'),
                            child: Text(t('Resume', '恢复协同')))
                      else
                        OutlinedButton(
                            key: const ValueKey('grant-pause'),
                            onPressed: _busy
                                ? null
                                : () => _call('pausePhoneCollaboration'),
                            child: Text(t('Pause', '暂停协同'))),
                      TextButton(
                          key: const ValueKey('grant-revoke'),
                          onPressed: _busy
                              ? null
                              : () => _call('setPhoneCollaboration', false),
                          child: Text(t('Revoke access', '撤销授权'))),
                    ]),
                  ] else if (_loaded && !_error && widget.canStart) ...[
                    SwitchListTile.adaptive(
                        key: const ValueKey('grant-options'),
                        contentPadding: EdgeInsets.zero,
                        value: _expanded,
                        onChanged:
                            _busy ? null : (v) => setState(() => _expanded = v),
                        title: Text(
                            t('Allow ongoing collaboration', '允许这台电脑持续协同'),
                            style: AppTextStyle.callout
                                .of(context, emphasized: true)),
                        subtitle: Text(
                            t('Choose access and duration', '选择范围和期限后确认'),
                            style: MozeStyle.metadata(context))),
                    if (_expanded) ...[
                      MozeStyle.divider(context),
                      const SizedBox(height: MozeStyle.inset),
                      Text(label, style: MozeStyle.title(context)),
                      const SizedBox(height: 4),
                      Text(
                          t('On the same Wi-Fi, access continues in the background and while locked. Use the notification to pause.',
                              '同一 Wi-Fi 下，锁屏和离开本页后仍可协同。可在通知栏随时暂停。'),
                          style: scopeText),
                      const SizedBox(height: MozeStyle.inset),
                      SettingsGroup(
                        child: Column(children: [
                          for (final scope in _allowed) ...[
                            if (scope != _allowed.first)
                              MozeStyle.divider(context,
                                  indent:
                                      MozeStyle.touchTarget + MozeStyle.inset),
                            CheckboxListTile(
                                key: ValueKey('grant-scope-$scope'),
                                title: Text(_label(scope), style: scopeText),
                                contentPadding:
                                    const EdgeInsetsDirectional.only(
                                        start: 4, end: 8),
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                value: _selected.contains(scope),
                                onChanged: _busy
                                    ? null
                                    : (checked) => setState(() {
                                          if (checked == true) {
                                            _selected.add(scope);
                                          } else {
                                            _selected.remove(scope);
                                          }
                                        })),
                          ],
                        ]),
                      ),
                      const SizedBox(height: MozeStyle.gap),
                      if (_selected.contains('chat') ||
                          _selected.contains('terminal'))
                        Padding(
                          padding: const EdgeInsets.only(bottom: MozeStyle.gap),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.info_outline, size: 18,
                                  color: MozeStyle.color(context, MozeTone.attention)),
                              const SizedBox(width: MozeStyle.gap),
                              Expanded(child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 4,
                                children: [
                                  if (_selected.contains('chat'))
                                    Text(t('Sending can use model credits.',
                                        '发送消息可能消耗模型额度。'), style: scopeText),
                                  if (_selected.contains('terminal'))
                                    Text(t('Output may include private data and keys.',
                                        '终端输出可能包含隐私内容和密钥。'), style: scopeText),
                                ],
                              )),
                            ],
                          ),
                        ),
                      if (_selected.containsAll({'chat', 'files', 'tasks'}))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(t(
                              'Includes searching messages, filenames and tasks.',
                              '包含搜索消息、文件名和任务。'), style: MozeStyle.metadata(context)),
                        ),
                      Text(
                          t('Photos, clipboard, terminal input and tool approvals still need review on the phone.',
                              '照片、剪贴板、终端输入及工具审批仍需在手机确认。'),
                          style: MozeStyle.metadata(context)),
                      MozeSectionHeader(t('Duration', '有效期')),

                      // The selected track preserves its width as access
                      // changes; narrow screens retain every translated term.
                      SegmentedControl<int>(
                        value: _hours,
                        keyFor: (hours) => ValueKey('grant-hours-$hours'),
                        scrollbarKey: const ValueKey('grant-duration-scrollbar'),
                        segments: [
                          (1, t('1 hour', '1 小时')),
                          (24, t('1 day', '1 天')),
                          (168, t('7 days', '7 天')),
                          (720, t('30 days', '30 天')),
                        ],
                        onChanged: _busy ? null : (hours) => setState(() => _hours = hours),
                      ),
                      const SizedBox(height: MozeStyle.gap),
                      MozeActionRow(children: [
                        ElasticPress(
                            child: FilledButton(
                                key: const ValueKey('grant-confirm'),
                                onPressed: _busy || _selected.isEmpty
                                    ? null
                                    : () =>
                                        _call('setPhoneCollaboration', true),
                                child: Text(t('Authorize this Mac', '授权此电脑')))),
                      ]),
                    ],
                  ] else if (_loaded && !_error)
                    Text(t('No ongoing access', '未授权持续协同'),
                        style: MozeStyle.metadata(context)),
                ]),
          ),
        ),
      ),
    ]);
  }
}
