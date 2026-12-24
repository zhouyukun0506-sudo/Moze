// Moze 0.7.0 F6 cross-device delegation UI. Two real flows on the existing
// paired-Mac Companion: Mac shared directory -> phone, and phone materials ->
// Mac editable pre-meeting checklist. All writes use narrow structured routes.
import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/moze_bridge.dart';
import '../../widgets/moze_product_components.dart';
import '../v060/doc_editor_page.dart';
import '../v060/editable_doc.dart';
import 'action_schedule_700.dart';


import 'assistant_store_700.dart';
import 'delegation_voice_700.dart';
import 'island_shell_700.dart';
import 'v070_delegation.dart';
import 'v070_platform.dart';
import 'v070_ui_common.dart';

String _expiryTimeText(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.month}-${d.day} ${two(d.hour)}:${two(d.minute)}';
}

String mozeV070StepStatusLabel(
  BuildContext context,
  MozeDelegationStepStatus status,
) =>
    switch (status) {
      MozeDelegationStepStatus.pending =>
        mozeV070Label(context, 'Pending', '等待'),
      MozeDelegationStepStatus.awaitingUser =>
        mozeV070Label(context, 'Needs you', '等你决定'),
      MozeDelegationStepStatus.ready => mozeV070Label(context, 'Ready', '可执行'),
      MozeDelegationStepStatus.running =>
        mozeV070Label(context, 'Running', '进行中'),
      MozeDelegationStepStatus.done => mozeV070Label(context, 'Done', '已完成'),
      MozeDelegationStepStatus.failed => mozeV070Label(context, 'Failed', '失败'),
      MozeDelegationStepStatus.awaitingVerify =>
        mozeV070Label(context, 'Needs verification', '待只读核对'),
      MozeDelegationStepStatus.skipped =>
        mozeV070Label(context, 'Skipped', '已跳过'),
      MozeDelegationStepStatus.cancelled =>
        mozeV070Label(context, 'Cancelled', '已取消'),
    };

MozeTone mozeV070StepTone(MozeDelegationStepStatus status) => switch (status) {
      MozeDelegationStepStatus.done => MozeTone.active,
      MozeDelegationStepStatus.failed ||
      MozeDelegationStepStatus.awaitingVerify =>
        MozeTone.error,
      MozeDelegationStepStatus.awaitingUser ||
      MozeDelegationStepStatus.ready =>
        MozeTone.attention,
      MozeDelegationStepStatus.running => MozeTone.active,
      _ => MozeTone.neutral,
    };

class MozeV070DelegationPage extends StatefulWidget {
  const MozeV070DelegationPage({
    super.key,
    required this.workspaceScope,
    this.deviceId,
    this.deviceLabel,
    this.initialMode = 'download',
    this.initialDraft,
    this.focusPlanId,
  });

  final String workspaceScope;
  final String? deviceId;
  final String? deviceLabel;
  final String initialMode;
  final MozeActionDraft? initialDraft;
  final String? focusPlanId;

  @override
  State<MozeV070DelegationPage> createState() => _MozeV070DelegationPageState();
}

class _MozeV070DelegationPageState extends State<MozeV070DelegationPage> {
  final _store = MozeAssistant700Store.shared;
  final _controller = MozeV070DelegationController.shared;
  final _filter = TextEditingController();
  final _noticeTitle = TextEditingController();
  final _noticeBody = TextEditingController();
  final _missingFields = TextEditingController();
  final _targetDirLabel = TextEditingController(text: 'Mac 端选定目录');
  final _docPreview = TextEditingController();
  MozeActionDraft? _sourceDraft;

  List<Map<String, Object?>> _computers = const [];
  bool _loadingDevices = true;
  String? _deviceError;
  String? _deviceId;
  String? _deviceLabel;
  bool _deviceOnline = false;
  String? _preferredDeviceTip;
  Set<String> _deviceCapabilities = const {};
  String? _capabilityError;
  bool _loadingCapabilities = false;

  String _mode = 'download';
  List<MozeDelegationCandidate> _candidates = const [];
  String? _selectedCandidateId;
  bool _loadingCandidates = false;
  String? _listError;
  String? _listLabel;
  String? _planId;
  String? _prepPlanId;
  String? _actionError;
  bool _sending = false;

  List<Map<String, Object?>> _uploadedMaterials = const [];
  bool _uploadingMaterials = false;
  String? _prepError;
  String? _prepLocation;
  String? _prepSha;
  int _prepBytes = 0;
  String? _prepLocalDocId;
  bool _creatingPrep = false;
  bool _focusPlanApplied = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    if (widget.initialDraft != null) {
      _sourceDraft = widget.initialDraft;
      _noticeTitle.text = widget.initialDraft!.title;
      _noticeBody.text = widget.initialDraft!.rawText;
    }
    _deviceId = widget.deviceId;
    _deviceLabel = widget.deviceLabel;
    _store.addListener(_changed);
    _controller.addListener(_changed);
    unawaited(_store.ensureLoaded(widget.workspaceScope).then((_) {
      _applyInitialFocus();
    }));
    unawaited(_loadDevices());
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    _controller.removeListener(_changed);
    _filter.dispose();
    _noticeTitle.dispose();
    _noticeBody.dispose();
    _missingFields.dispose();
    _targetDirLabel.dispose();
    _docPreview.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    _applyInitialFocus();
    final plan = _activePlan;
    if (plan != null && plan.status == 'cancelled') {
      // Keep the plan visible for its receipt, but leave no busy state behind.
    }
    setState(() {});
  }

  void _applyInitialFocus() {
    if (_focusPlanApplied || widget.focusPlanId == null) return;
    final plan = _store
        .plansFor(widget.workspaceScope)
        .where((p) => p.id == widget.focusPlanId)
        .firstOrNull;
    if (plan == null) return;
    _focusPlanApplied = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_openPlan(plan));
    });
  }

  Future<void> _loadDevices() async {
    setState(() {
      _loadingDevices = true;
      _deviceError = null;
    });
    try {
      await _store.ensureLoaded(widget.workspaceScope);
      final raw = await mozeFrontendChannel
          .invokeListMethod<Object?>('getComputerConnections')
          .timeout(const Duration(seconds: 12));
      final rows = <Map<String, Object?>>[
        for (final r in raw ?? const [])
          if (r is Map) Map<String, Object?>.from(r),
      ];
      if (!mounted) return;
      final pref = mozeResolvePreference(
        prefs: _store.prefsFor(widget.workspaceScope),
        kind: MozePrefKind.preferredDevice,
        workspace: widget.workspaceScope,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      final preferredNeedle = '${pref.value ?? ''}'.trim().toLowerCase();
      Map<String, Object?>? preferredRow;
      String? preferredProblem;
      if (preferredNeedle.isNotEmpty) {
        final byId = rows
            .where((r) =>
                '${r['id'] ?? ''}'.trim().toLowerCase() == preferredNeedle)
            .toList(growable: false);
        if (byId.length == 1) {
          preferredRow = byId.first;
        } else {
          final byName = rows
              .where((r) => [
                    '${r['label'] ?? ''}'.trim().toLowerCase(),
                    '${r['serverName'] ?? ''}'.trim().toLowerCase(),
                  ].any((name) => name.isNotEmpty && name == preferredNeedle))
              .toList(growable: false);
          if (byName.length == 1) {
            preferredRow = byName.first;
          } else if (byName.length > 1) {
            preferredProblem = mozeV070Label(
              context,
              'The preferred device name matches more than one Mac. Choose the exact device above.',
              '偏好设备名称匹配到多台 Mac，请在上方明确选择具体设备。',
            );
          } else {
            preferredProblem = mozeV070Label(
              context,
              'The preferred device is not in the paired list. Choose a paired Mac.',
              '偏好设备不在当前已配对列表中，请选择一台已配对 Mac。',
            );
          }
        }
      }
      final chosen = _deviceId ??
          (preferredRow == null ? null : '${preferredRow['id'] ?? ''}') ??
          (preferredNeedle.isEmpty
              ? rows
                  .where((r) => r['online'] == true)
                  .map((r) => '${r['id'] ?? ''}')
                  .firstOrNull
              : null);
      final row = rows.where((r) => '${r['id'] ?? ''}' == chosen).firstOrNull;
      setState(() {
        _computers = rows;
        _deviceId = chosen;
        _deviceLabel ??= row == null ? null : '${row['label'] ?? 'Mac'}';
        _deviceOnline = row?['online'] == true;
        _preferredDeviceTip =
            preferredRow != null && chosen == '${preferredRow['id'] ?? ''}'
                ? pref.sourceLabel
                : preferredProblem;
        _loadingDevices = false;
      });
      if (_deviceId != null) {
        await _loadDeviceCapabilities();
        if (!mounted) return;
        await _refreshCandidates();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingDevices = false;
          _deviceError = _deviceId != null
              ? null
              : mozeV070Label(
                  context,
                  'Could not read paired computers. Open Devices & Pairing to check the connection.',
                  '无法读取已配对电脑。请到“设备与配对”检查连接。',
                );
        });
      }
    }
  }

  Future<void> _loadDeviceCapabilities() async {
    final id = _deviceId;
    if (id == null || id.isEmpty) {
      if (mounted) {
        setState(() {
          _deviceCapabilities = const {};
          _capabilityError = null;
          _loadingCapabilities = false;
        });
      }
      return;
    }
    setState(() {
      _loadingCapabilities = true;
      _capabilityError = null;
    });
    final result = await _controller.loadCapabilities(id);
    if (!mounted || _deviceId != id) return;
    setState(() {
      _loadingCapabilities = false;
      _deviceCapabilities = result.capabilities;
      _capabilityError = result.error;
    });
  }

  String? _capabilityProblem() {
    if (_capabilityError != null) return _capabilityError;
    final missing = <String>[
      if (!_deviceCapabilities.contains('pair')) '配对',
      if (!_deviceCapabilities.contains('transferFile')) '文件传输',
      if (!_deviceCapabilities.contains('assistantFiles')) '助手文件能力',
    ];
    if (missing.isEmpty) return null;
    return mozeV070Label(
      context,
      'This delegation cannot start yet. The Mac has not confirmed: ${missing.join(", ")}. Enable the separate permissions on the Mac; pairing alone does not grant them.',
      '这条委托还不能开始：Mac 尚未确认 ${missing.join("、")}。请到 Mac 上分别开启对应权限；仅配对不会自动授予这些能力。',
    );
  }

  Future<void> _refreshCandidates() async {
    final id = _deviceId;
    if (id == null || id.isEmpty) return;
    setState(() {
      _loadingCandidates = true;
      _listError = null;
    });
    try {
      final res = await _controller.listCandidates(
        id,
        name: _filter.text.trim().isEmpty ? null : _filter.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _loadingCandidates = false;
        _candidates = res.candidates;
        _listError = res.error;
        _listLabel = res.label;
        if (_selectedCandidateId != null &&
            !_candidates.any((c) => c.id == _selectedCandidateId)) {
          _selectedCandidateId = null;
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingCandidates = false;
          _listError = '${e is PlatformException ? (e.message ?? e.code) : e}';
        });
      }
    }
  }

  MozeDelegationPlan? get _activePlan {
    final id = _mode == 'download' ? _planId : _prepPlanId;
    if (id == null) return null;
    return _store
        .plansFor(widget.workspaceScope)
        .where((p) => p.id == id)
        .firstOrNull;
  }

  ({String token, String label, String source}) _fileDestinationPreview() {
    final pref = mozeResolvePreference(
      prefs: _store.prefsFor(widget.workspaceScope),
      kind: MozePrefKind.fileDestination,
      workspace: widget.workspaceScope,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    final token = '${pref.value ?? ''}'.trim().toLowerCase() == 'inbox'
        ? 'inbox'
        : 'task';
    return (
      token: token,
      label: token == 'inbox'
          ? mozeV070Label(context, 'App inbox', '应用收件箱')
          : mozeV070Label(context, 'Delegation task folder', '委托任务文件夹'),
      source: pref.sourceLabel,
    );
  }

  List<MozeDelegationPlan> get _devicePlans {
    final id = _deviceId;
    if (id == null) return const [];
    final list = _store
        .plansFor(widget.workspaceScope)
        .where((p) => p.steps.any((s) => s.deviceId == 'mac:$id'))
        .toList()
      ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return list.take(6).toList(growable: false);
  }

  String _failure(Map<String, Object?> res, String fallback) {
    final raw = res['error'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    final status = res['status'] ?? res['code'];
    if (status == 'permission' || status == 'file_revoked') {
      return mozeV070Label(
        context,
        'File transfer is not allowed for this Mac. Enable File transfer in Remote access settings on the Mac for this device.',
        '这台 Mac 尚未允许此设备传文件。请在 Mac 的远程访问设置中为本设备开启“文件传输”。',
      );
    }
    if (status == 'unpaired' || status == 'revoked') {
      return mozeV070Label(
        context,
        'This Mac pairing or grant was revoked. Pair again before delegating.',
        '这台 Mac 的配对或授权已撤销，请重新配对后再委托。',
      );
    }
    if (status == 'offline' || status == 'timeout') {
      return mozeV070Label(
        context,
        'The Mac is offline. The task stays pending; use read-only verification after it reconnects.',
        'Mac 当前离线。任务保持待处理；重新连接后先只读核对，不会重复写入。',
      );
    }
    return fallback;
  }

  Future<void> _prepareTransfer() async {
    if (_sending || _controller.isBusy(_planId ?? '')) return;
    final id = _deviceId;
    if (id == null) {
      setState(() => _actionError =
          mozeV070Label(context, 'Choose a paired Mac first', '请先选择已配对 Mac'));
      return;
    }
    await _loadDeviceCapabilities();
    if (!mounted) return;
    final capabilityProblem = _capabilityProblem();
    if (capabilityProblem != null) {
      setState(() => _actionError = capabilityProblem);
      return;
    }
    final candidate =
        _candidates.where((c) => c.id == _selectedCandidateId).firstOrNull;
    if (candidate == null) {
      setState(() => _actionError = mozeV070Label(
          context, 'Select one candidate version first', '请先核对并选一份候选版本'));
      return;
    }
    setState(() {
      _sending = true;
      _actionError = null;
    });
    try {
      var planId = _planId;
      final existing = planId == null ? null : _activePlan;
      if (planId == null ||
          existing == null ||
          existing.status == 'cancelled') {
        final created = await _controller.createFileTransferPlan(
          workspace: widget.workspaceScope,
          deviceId: id,
          deviceLabel: _deviceLabel ?? 'Mac',
          candidates: _candidates,
        );
        if (created.plan == null) {
          if (mounted) {
            setState(() {
              _sending = false;
              _actionError = created.error ??
                  mozeV070Label(context, 'Could not create the plan', '无法创建委托');
            });
          }
          return;
        }
        planId = created.plan!.id;
        _planId = planId;
      }
      await _controller.selectCandidate(
          widget.workspaceScope, planId, candidate);
    } catch (e) {
      if (mounted) {
        setState(() {
          _sending = false;
          _actionError = mozeV070FailureText(context, e,
              mozeV070Label(context, 'Could not prepare', '无法准备委托'));
        });
      }
      return;
    }
    if (mounted) {
      setState(() => _sending = false);
    }
  }

  Future<void> _sendSelected() async {
    final planId = _planId;
    if (planId == null || _sending) return;
    await _loadDeviceCapabilities();
    if (!mounted) return;
    final capabilityProblem = _capabilityProblem();
    if (capabilityProblem != null) {
      setState(() => _actionError = capabilityProblem);
      return;
    }
    setState(() {
      _sending = true;
      _actionError = null;
    });
    try {
      final res = await _controller.sendSelectedToPhone(
        widget.workspaceScope,
        planId,
        userConfirmed: true,
      );
      if (!mounted) return;
      if (res['ok'] == true && res['status'] == 'received') {
        mozeV070Report(context,
            mozeV070Label(context, 'Phone received this file', '手机已收到这份文件'));
      } else {
        setState(() => _actionError = _failure(
            res, mozeV070Label(context, 'Transfer did not complete', '传输未完成')));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _actionError = mozeV070FailureText(
            context, e, mozeV070Label(context, 'Transfer failed', '传输失败')));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _planAction(String kind) async {
    final planId = _activePlan?.id;
    if (planId == null) return;
    try {
      final res = await _controller.transition(
        widget.workspaceScope,
        planId,
        MozeDelegationEvent(kind: kind),
      );
      if (mounted && res != null) {
        mozeV070Report(context, res.note);
      }
      if (kind == 'resume' && _mode == 'download') {
        // Resuming does not re-upload automatically; the next explicit
        // action remains the send button / read-only verification.
      }
    } catch (e) {
      if (mounted) {
        setState(() => _actionError = mozeV070FailureText(context, e,
            mozeV070Label(context, 'Plan update failed', '委托更新失败')));
      }
    }
  }

  Future<void> _verifyDownload(String planId) async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _actionError = null;
    });
    try {
      final res = await _controller.resumeVerify(widget.workspaceScope, planId);
      if (!mounted) return;
      if (res['ok'] != true) {
        setState(() => _actionError = _failure(
            res, mozeV070Label(context, 'Could not verify', '无法核对委托')));
      } else if (res['status'] == 'received') {
        mozeV070Report(context,
            mozeV070Label(context, 'Verified existing output', '已核对已有结果'));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _actionError = mozeV070FailureText(
            context, e, mozeV070Label(context, 'Could not verify', '无法核对委托')));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _openPath(String path, {String action = 'open'}) async {
    try {
      final res = await _controller.openReceivedFile(path, action: action);
      if (!mounted) return;
      if (res['ok'] != true) {
        mozeV070Report(
          context,
          res['error'] is String
              ? res['error'] as String
              : mozeV070Label(context, 'Could not open this file', '无法打开这份文件'),
          error: true,
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(context, e,
              mozeV070Label(context, 'Could not open this file', '无法打开这份文件')),
          error: true,
        );
      }
    }
  }

  Future<void> _verifyPrep(MozeDelegationPlan plan) async {
    if (_creatingPrep) return;
    setState(() {
      _creatingPrep = true;
      _prepError = null;
    });
    try {
      final res = await _controller.verifyPrepDoc(
        widget.workspaceScope,
        plan.id,
      );
      if (!mounted) return;
      if (res['ok'] == true &&
          (res['status'] == 'verified' ||
              res['status'] == 'already_completed')) {
        setState(() {
          _prepLocation = res['location'] as String? ?? _prepLocation;
          _prepSha = res['sha256'] as String? ?? _prepSha;
          _prepBytes =
              res['bytes'] is num ? (res['bytes'] as num).toInt() : _prepBytes;
          _creatingPrep = false;
        });
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            'Existing Mac output verified read-only; nothing was written again',
            '已只读核对 Mac 上已有结果，没有重复写入',
          ),
        );
      } else {
        setState(() {
          _creatingPrep = false;
          _prepError = _failure(
            res,
            mozeV070Label(
              context,
              'Could not verify existing Mac output',
              '无法核对 Mac 上已有结果',
            ),
          );
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _creatingPrep = false;
          _prepError = mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not verify', '无法核对'),
          );
        });
      }
    }
  }

  Future<void> _pickMacDirectory(String purpose) async {
    if (defaultTargetPlatform != TargetPlatform.macOS) {
      mozeV070Report(
        context,
        mozeV070Label(
          context,
          'Choose the folder in Moze on the Mac itself. A phone cannot remotely broaden the Mac directory scope.',
          '目录范围必须在 Mac 上的 Moze 里选择；手机不能远程扩大 Mac 目录范围。',
        ),
        error: true,
      );
      return;
    }
    final res = await MozeV070Native.instance.pickDirectory(purpose: purpose);
    if (!mounted) return;
    if (res['ok'] == true) {
      if (purpose == 'share') {
        await _refreshCandidates();
      } else {
        setState(() {
          _targetDirLabel.text =
              res['label'] is String ? res['label'] as String : '已选目录';
        });
        if (_prepPlanId != null) {
          await _persistPrepReceipts();
        }
      }
    } else if (res['code'] != 'cancelled') {
      mozeV070Report(
        context,
        res['error'] is String
            ? res['error'] as String
            : mozeV070Label(
                context, 'Could not choose the directory', '无法选择目录'),
        error: true,
      );
    }
  }

  Future<void> _pickSourceDraft() async {
    final drafts = _store
        .draftsFor(widget.workspaceScope)
        .where((d) => d.title.trim().isNotEmpty || d.rawText.trim().isNotEmpty)
        .take(12)
        .toList(growable: false);
    final picked = await showModalBottomSheet<MozeActionDraft>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          children: [
            Text(mozeV070Label(context, 'Use an existing draft', '从现有草案带入'),
                style: Theme.of(context).textTheme.titleMedium),
            if (drafts.isEmpty)
              Padding(
                padding: const EdgeInsets.all(18),
                child: Text(mozeV070Label(
                  context,
                  'No parsed drafts in this workspace yet.',
                  '当前工作区还没有已解析草案。',
                )),
              )
            else
              for (final d in drafts)
                ListTile(
                  key: ValueKey('v070-delegation-draft-${d.id}'),
                  title: Text(d.title,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    d.rawText.trim().isEmpty ? d.rawText : d.rawText.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.pop(sheetContext, d),
                ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _noticeTitle.text = picked.title;
        _noticeBody.text = picked.rawText;
        _sourceDraft = picked;
        _prepError = null;
        _prepLocation = null;
        _prepLocalDocId = null;
      });
    }
  }

  List<String> _missingList() => [
        for (final s in _missingFields.text.split(RegExp(r'[，,、\n]')))
          if (s.trim().isNotEmpty) s.trim(),
      ];

  Future<void> _uploadMaterials() async {
    final deviceId = _deviceId;
    if (deviceId == null || _uploadingMaterials) return;
    await _loadDeviceCapabilities();
    if (!mounted) return;
    final capabilityProblem = _capabilityProblem();
    if (capabilityProblem != null) {
      setState(() => _prepError = capabilityProblem);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(mozeV070Label(context,
            'Upload phone materials to this Mac?', '把这些手机材料传到这台 Mac？')),
        content: Text(mozeV070Label(
          context,
          'The selected files go through the existing file-transfer permission and land in the Mac download folder. Nothing is sent to other devices or external services.',
          '仅通过现有文件传输授权发到这台 Mac 的下载位置，不会传给其他设备或外部服务。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(context, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('v070-delegation-upload-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(context, 'Choose & upload', '选择并上传')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _uploadingMaterials = true;
      _prepError = null;
    });
    try {
      final res = await _controller.pickAndUploadMaterials(
        widget.workspaceScope,
        deviceId,
        planId: _prepPlanId,
      );
      if (!mounted) return;
      if (res.error != null) {
        setState(() => _prepError = res.error);
      } else if (res.uploaded.isNotEmpty) {
        setState(() {
          _uploadedMaterials = [..._uploadedMaterials, ...res.uploaded];
        });
        await _persistPrepReceipts();
        if (_noticeTitle.text.trim().isNotEmpty ||
            _noticeBody.text.trim().isNotEmpty) {
          await _buildPreview();
        }
        if (!mounted) return;
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            '${res.uploaded.length} material(s) uploaded and verified by receipt',
            '已上传并核对 ${res.uploaded.length} 份材料回执',
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _prepError = mozeV070FailureText(
            context, e, mozeV070Label(context, 'Upload failed', '上传失败')));
      }
    } finally {
      if (mounted) setState(() => _uploadingMaterials = false);
    }
  }

  List<String> _materialLines() {
    final lines = <String>[];
    final draft = _sourceDraft;
    if (draft != null) {
      for (final m in draft.materials) {
        lines.add(
          '${m.title}'
          '${m.sha256 == null || m.sha256!.isEmpty ? "" : " · SHA-256 ${m.sha256}"}',
        );
      }
    }
    for (final m in _uploadedMaterials) {
      final sha = m['sha256'];
      lines.add(
        '${m['name'] ?? '材料'}'
        '${sha is String && sha.isNotEmpty ? " · SHA-256 $sha" : ""}'
        '${m['bytes'] is num ? " · ${mozeV070Bytes((m['bytes'] as num).toInt())}" : ""}',
      );
    }
    return lines.toSet().toList(growable: false);
  }

  String _prepInputsJson() => jsonEncode({
        'noticeTitle': _noticeTitle.text.trim(),
        'noticeBody': _noticeBody.text.trim(),
        'missingFields': _missingList(),
        'materials': _materialLines(),
        'targetDirLabel': _targetDirLabel.text.trim(),
      });

  Map<String, String> _mergedPrepReceipts(
    Map<String, String> existing, {
    bool? draftOnly,
  }) {
    final out = Map<String, String>.from(existing)
      ..removeWhere((key, _) => key.startsWith('material_'));
    out['prep_inputs'] = _prepInputsJson();
    for (var i = 0; i < _uploadedMaterials.length; i++) {
      final item = _uploadedMaterials[i];
      out['material_${i + 1}_name'] = '${item['name'] ?? ''}';
      out['material_${i + 1}_sha256'] = '${item['sha256'] ?? ''}';
      out['material_${i + 1}_bytes'] = '${item['bytes'] ?? 0}';
    }
    if (draftOnly == true) {
      out['draft_only'] = 'true';
    } else if (draftOnly == false) {
      out.remove('draft_only');
    }
    return out;
  }

  Future<void> _persistPrepReceipts({bool? draftOnly}) async {
    final planId = _prepPlanId;
    if (planId == null) return;
    final plan = _store
        .plansFor(widget.workspaceScope)
        .where((p) => p.id == planId)
        .firstOrNull;
    if (plan == null) return;
    final nextReceipts = _mergedPrepReceipts(
      plan.receipts,
      draftOnly: draftOnly,
    );
    final previousInputs = plan.receipts['prep_inputs'];
    final inputsChanged =
        previousInputs != null && previousInputs != nextReceipts['prep_inputs'];
    final targetLabel = _targetDirLabel.text.trim();
    final remoteTouched = plan.steps.any((s) =>
        const {
          'deliverToMac',
          'createChecklist',
          'returnResult',
          'transfer',
        }.contains(s.id) &&
        s.status != MozeDelegationStepStatus.pending &&
        s.status != MozeDelegationStepStatus.skipped &&
        s.status != MozeDelegationStepStatus.cancelled);
    await _store.upsertPlan(
      widget.workspaceScope,
      plan.copyWith(
        targetDir: targetLabel.isEmpty ? null : targetLabel,
        receipts: nextReceipts,
      ),
    );
    if (inputsChanged &&
        remoteTouched &&
        plan.status != 'done' &&
        plan.status != 'cancelled') {
      await _store.applyPlanEvent(
        widget.workspaceScope,
        plan.id,
        const MozeDelegationEvent(kind: 'fileReplaced'),
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  Future<void> _reconfirmPrep(MozeDelegationPlan plan) async {
    if (_creatingPrep) return;
    setState(() {
      _creatingPrep = true;
      _prepError = null;
    });
    try {
      await _persistPrepReceipts();
      final res = await _controller.confirmUpdatedInputs(
        widget.workspaceScope,
        plan.id,
      );
      if (!mounted) return;
      if (res == null) {
        setState(() => _prepError = mozeV070Label(
              context,
              'Another step is still running',
              '另一个步骤仍在执行',
            ));
      } else {
        setState(() {
          _prepError = null;
        });
        mozeV070Report(context, res.note);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _prepError = mozeV070FailureText(
              context,
              e,
              mozeV070Label(
                context,
                'Could not reconfirm inputs',
                '无法重新确认输入',
              ),
            ));
      }
    } finally {
      if (mounted) setState(() => _creatingPrep = false);
    }
  }

  Future<void> _removeUploadedMaterial(int index) async {
    if (index < 0 || index >= _uploadedMaterials.length || _creatingPrep)
      return;
    final next = List<Map<String, Object?>>.from(_uploadedMaterials)
      ..removeAt(index);
    setState(() {
      _uploadedMaterials = List.unmodifiable(next);
      _prepError = null;
    });
    try {
      await _persistPrepReceipts();
      if (_noticeTitle.text.trim().isNotEmpty ||
          _noticeBody.text.trim().isNotEmpty ||
          _docPreview.text.trim().isNotEmpty) {
        await _buildPreview();
      }
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            'Material removed from this delegation preview',
            '已从这次委托的材料中移除',
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not update materials', '无法更新材料'),
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _buildPreview() async {
    if (_noticeTitle.text.trim().isEmpty && _noticeBody.text.trim().isEmpty) {
      setState(() => _prepError = mozeV070Label(
          context, 'Enter a notice or choose a draft first', '请先填写会议通知或带入草案'));
      return;
    }
    final draft = _sourceDraft;
    final missing = _missingList();
    final content = _controller.buildPrepDocMarkdown(
      noticeTitle: _noticeTitle.text.trim(),
      draft: draft,
      materialLines: _materialLines(),
      missingFields: missing,
      tzOffsetMinutes:
          draft?.tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes,
    );
    _docPreview.text = content;
    setState(() {
      _prepError = null;
      _prepLocation = null;
      _prepLocalDocId = null;
    });
  }

  Future<void> _executePrep() async {
    final deviceId = _deviceId;
    if (deviceId == null || _creatingPrep) return;
    final title = _noticeTitle.text.trim().isEmpty
        ? mozeV070Label(context, 'Meeting checklist', '会前清单')
        : _noticeTitle.text.trim();
    if (_docPreview.text.trim().isEmpty) {
      await _buildPreview();
      if (_docPreview.text.trim().isEmpty || !mounted) return;
    }
    await _loadDeviceCapabilities();
    if (!mounted) return;
    final capabilityProblem = _capabilityProblem();
    if (capabilityProblem != null) {
      setState(() => _prepError = capabilityProblem);
      return;
    }
    final missing = _missingList();
    final materials = _materialLines();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(mozeV070Label(
            context, 'Create this checklist on the Mac?', '在 Mac 上新建这份会前清单？')),
        content: Text(mozeV070Label(
          context,
          missing.isEmpty
              ? 'The Mac will write one markdown file into its user-selected checklist directory and read it back before reporting success.'
              : 'Some fields are still missing: ${missing.join(", ")}. They will be listed as open checkboxes; Moze will not search beyond your selected materials.',
          missing.isEmpty
              ? 'Mac 会在用户选定的清单目录里新建一份 Markdown 文件，并回读摘要后才显示成功。'
              : '仍有缺项：${missing.join("、")}。它们会列为待确认项；Moze 不会擅自扩大资料搜索范围。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(context, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('v070-delegation-prep-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(context, 'Create on Mac', '在 Mac 新建')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _creatingPrep = true;
      _prepError = null;
      _prepLocation = null;
      _prepLocalDocId = null;
    });
    try {
      var planId = _prepPlanId;
      if (planId == null ||
          _store.plansFor(widget.workspaceScope).none((p) => p.id == planId)) {
        final initialReceipts = _mergedPrepReceipts(const {});
        final created = await _controller.createPrepPlan(
          workspace: widget.workspaceScope,
          deviceId: deviceId,
          deviceLabel: _deviceLabel ?? 'Mac',
          noticeTitle: title,
          materials: materials,
          missingFields: missing,
          targetDir: _targetDirLabel.text.trim().isEmpty
              ? 'Mac 端选定目录'
              : _targetDirLabel.text.trim(),
          initialReceipts: initialReceipts,
        );
        if (created.plan == null) {
          if (mounted) {
            setState(() {
              _creatingPrep = false;
              _prepError = created.error ??
                  mozeV070Label(context, 'Could not create plan', '无法创建委托');
            });
          }
          return;
        }
        planId = created.plan!.id;
        _prepPlanId = planId;
      } else {
        await _persistPrepReceipts();
      }
      final currentPlan = _store
          .plansFor(widget.workspaceScope)
          .where((p) => p.id == planId)
          .firstOrNull;
      if (currentPlan?.paused == true) {
        if (currentPlan?.receipts['draft_only'] == 'true') {
          await _store.applyPlanEvent(
            widget.workspaceScope,
            planId,
            const MozeDelegationEvent(kind: 'resume'),
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
        } else if (mounted) {
          setState(() {
            _creatingPrep = false;
            _prepError = mozeV070Label(
              context,
              'This delegation is paused. Resume it before writing to the Mac.',
              '这条委托已暂停，请先继续后再写入 Mac。',
            );
          });
          return;
        }
      }
      final safeTitle =
          mozeV070SafeFileName(title.trim().isEmpty ? '会前清单' : title.trim());
      final res = await _controller.executePrepDoc(
        widget.workspaceScope,
        planId,
        title: title,
        content: _docPreview.text,
        fileName: '${safeTitle}_会前清单.md',
        userConfirmed: true,
        materialLines: materials,
        missingFields: missing,
      );
      if (!mounted) return;
      if (res['ok'] == true &&
          (res['status'] == 'created' || res['status'] == 'existing')) {
        setState(() {
          _prepLocation = res['location'] as String?;
          _prepSha = res['sha256'] as String?;
          _prepBytes = res['bytes'] is num ? (res['bytes'] as num).toInt() : 0;
          _prepLocalDocId = res['localDocId'] as String?;
          _creatingPrep = false;
        });
        await _persistPrepReceipts(draftOnly: false);
        if (!mounted) return;
        mozeV070Report(
          context,
          res['status'] == 'existing'
              ? mozeV070Label(context, 'Existing verified output reused',
                  '已核对并复用 Mac 上已有的清单')
              : mozeV070Label(context, 'Checklist created and verified on Mac',
                  '已在 Mac 新建会前清单并回读核对'),
        );
      } else {
        setState(() {
          _creatingPrep = false;
          _prepError = _failure(
              res,
              mozeV070Label(
                  context, 'Mac did not confirm the file', 'Mac 未确认写入这份清单'));
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _creatingPrep = false;
          _prepError = mozeV070FailureText(context, e,
              mozeV070Label(context, 'Could not create checklist', '无法创建会前清单'));
        });
      }
    }
  }

  Future<void> _openLocalPrepDoc() async {
    final docId = _prepLocalDocId;
    if (docId == null) return;
    try {
      await MozeEditableDocStore.shared.loadWorkspace(widget.workspaceScope);
      if (!mounted) return;
      if (MozeEditableDocStore.shared.docById(widget.workspaceScope, docId) ==
          null) {
        mozeV070Report(
          context,
          mozeV070Label(
              context, 'The local copy is no longer available', '本机副本已不存在'),
          error: true,
        );
        return;
      }
      await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (docContext) => Scaffold(
          body: SafeArea(
            child: MozeEditableDocView(
              store: MozeEditableDocStore.shared,
              workspaceScope: widget.workspaceScope,
              docId: docId,
              onClose: () => Navigator.pop(docContext),
              onJumpToSource: (_) {
                mozeV070Report(
                  docContext,
                  mozeV070Label(
                    docContext,
                    'Source is the verified Mac file receipt for this delegation.',
                    '来源是这次委托核对过的 Mac 文件回执。',
                  ),
                );
              },
            ),
          ),
        ),
      ));
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(context, e,
              mozeV070Label(context, 'Could not open local copy', '无法打开本机副本')),
          error: true,
        );
      }
    }
  }

  Future<void> _savePrepDraft() async {
    final deviceId = _deviceId;
    if (deviceId == null || _creatingPrep) return;
    if (_noticeTitle.text.trim().isEmpty &&
        _noticeBody.text.trim().isEmpty &&
        _docPreview.text.trim().isEmpty) {
      setState(() => _prepError = mozeV070Label(
            context,
            'Enter a notice or build a preview before saving a draft.',
            '请先填写会议通知或生成预览，再保存草稿。',
          ));
      return;
    }
    if (_docPreview.text.trim().isEmpty) {
      await _buildPreview();
      if (!mounted || _docPreview.text.trim().isEmpty) return;
    }
    setState(() {
      _creatingPrep = true;
      _prepError = null;
    });
    try {
      final title = _noticeTitle.text.trim().isEmpty
          ? mozeV070Label(context, 'Meeting checklist', '会前清单')
          : _noticeTitle.text.trim();
      final materials = _materialLines();
      final missing = _missingList();
      var planId = _prepPlanId;
      var existing = planId == null
          ? null
          : _store
              .plansFor(widget.workspaceScope)
              .where((p) => p.id == planId)
              .firstOrNull;
      if (existing?.status == 'done') {
        planId = null;
        existing = null;
        _prepPlanId = null;
      }
      if (planId == null || existing == null) {
        final created = await _controller.createPrepPlan(
          workspace: widget.workspaceScope,
          deviceId: deviceId,
          deviceLabel: _deviceLabel ?? 'Mac',
          noticeTitle: title,
          materials: materials,
          missingFields: missing,
          targetDir: _targetDirLabel.text.trim().isEmpty
              ? 'Mac 端选定目录'
              : _targetDirLabel.text.trim(),
          initialReceipts: _mergedPrepReceipts(const {}, draftOnly: true),
        );
        if (created.plan == null) {
          if (!mounted) throw created.error ?? StateError('plan not saved');
          throw MozeStoreFailure(
            created.error ??
                mozeV070Label(context, 'Could not save draft', '无法保存草稿'),
          );
        }
        planId = created.plan!.id;
        existing = created.plan;
        _prepPlanId = planId;
      }
      final hasRemoteProgress = existing!.steps.any((s) =>
          (s.id == 'deliverToMac' ||
              s.id == 'createChecklist' ||
              s.id == 'transfer') &&
          (s.status == MozeDelegationStepStatus.running ||
              s.status == MozeDelegationStepStatus.done ||
              s.status == MozeDelegationStepStatus.failed ||
              s.status == MozeDelegationStepStatus.awaitingVerify));
      final receipts = _mergedPrepReceipts(
        existing.receipts,
        draftOnly: hasRemoteProgress ? null : true,
      );
      await _store.upsertPlan(
        widget.workspaceScope,
        existing.copyWith(
          receipts: receipts,
          paused: hasRemoteProgress ? existing.paused : true,
          status: hasRemoteProgress ? existing.status : 'paused',
        ),
      );
      if (!mounted) return;
      setState(() {
        _creatingPrep = false;
        _prepLocation = null;
      });
      mozeV070Report(
        context,
        hasRemoteProgress
            ? mozeV070Label(
                context,
                'Local draft inputs updated; nothing was sent again.',
                '已更新本机草稿信息，没有再次发送到 Mac。',
              )
            : mozeV070Label(
                context,
                'Saved as a local draft only. Nothing was sent to the Mac yet.',
                '仅保存为本机草稿，尚未发送到 Mac。',
              ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _creatingPrep = false;
          _prepError = mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not save draft', '无法保存草稿'),
          );
        });
      }
    }
  }

  Future<void> _openPlan(MozeDelegationPlan plan) async {
    final isPrep = plan.steps.any((s) =>
        s.mode == MozeDelegationStepMode.createDoc ||
        s.mode == MozeDelegationStepMode.returnResult);
    final restoredMaterials = <Map<String, Object?>>[];
    if (isPrep) {
      for (var i = 1; i <= 20; i++) {
        final name = plan.receipts['material_${i}_name'];
        if (name == null || name.trim().isEmpty) continue;
        restoredMaterials.add({
          'name': name,
          'sha256': plan.receipts['material_${i}_sha256'] ?? '',
          'bytes':
              int.tryParse(plan.receipts['material_${i}_bytes'] ?? '') ?? 0,
        });
      }
    }
    Map<String, Object?>? restoredInputs;
    final rawInputs = plan.receipts['prep_inputs'];
    if (isPrep && rawInputs != null && rawInputs.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawInputs);
        if (decoded is Map) {
          restoredInputs = Map<String, Object?>.from(decoded);
        }
      } catch (_) {
        restoredInputs = null;
      }
    }
    setState(() {
      _mode = isPrep ? 'upload' : 'download';
      if (isPrep) {
        _prepPlanId = plan.id;
        _uploadedMaterials = List.unmodifiable(restoredMaterials);
        final create =
            plan.steps.where((s) => s.id == 'createChecklist').firstOrNull;
        _prepLocation = create?.resultLocation;
        _prepSha = create?.digest;
        _prepLocalDocId = plan.receipts['local_doc'];
        if (restoredInputs != null) {
          if (restoredInputs['noticeTitle'] is String) {
            _noticeTitle.text = restoredInputs['noticeTitle'] as String;
          }
          if (restoredInputs['noticeBody'] is String) {
            _noticeBody.text = restoredInputs['noticeBody'] as String;
          }
          if (restoredInputs['missingFields'] is List) {
            _missingFields.text = (restoredInputs['missingFields'] as List)
                .whereType<String>()
                .join('、');
          }
          if (restoredInputs['targetDirLabel'] is String &&
              (restoredInputs['targetDirLabel'] as String).trim().isNotEmpty) {
            _targetDirLabel.text = restoredInputs['targetDirLabel'] as String;
          }
          final storedMaterials = restoredInputs['materials'] is List
              ? (restoredInputs['materials'] as List)
                  .whereType<String>()
                  .toList(growable: false)
              : _materialLines();
          final missing = restoredInputs['missingFields'] is List
              ? (restoredInputs['missingFields'] as List)
                  .whereType<String>()
                  .toList(growable: false)
              : _missingList();
          _docPreview.text = _controller.buildPrepDocMarkdown(
            noticeTitle: _noticeTitle.text.trim(),
            draft: _sourceDraft,
            materialLines: storedMaterials,
            missingFields: missing,
            tzOffsetMinutes: _sourceDraft?.tzOffsetMinutes ??
                DateTime.now().timeZoneOffset.inMinutes,
          );
        } else if (_noticeTitle.text.trim().isEmpty) {
          _noticeTitle.text = plan.title;
        }
      } else {
        _planId = plan.id;
        _selectedCandidateId = plan.selectedFileId;
      }
      _actionError = null;
      _prepError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final plan = _activePlan;
    return MozeV070PageScaffold(
      title: mozeV070Label(context, 'Delegate to Mac', '跨设备委托'),
      actions: [
        IconButton(
          key: const ValueKey('v070-delegation-refresh'),
          tooltip: mozeV070Label(context, 'Refresh', '刷新'),
          onPressed: () {
            if (_deviceId == null) {
              unawaited(_loadDevices());
            } else {
              unawaited(_refreshCandidates());
            }
          },
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      child: ListView(
        padding: const EdgeInsets.only(bottom: 30),
        children: [
          MozeV070StoreFailureNotice(
            store: _store,
            workspace: widget.workspaceScope,
            onRetry: () => unawaited(_store.retryLoad(widget.workspaceScope)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: _deviceSelector(context),
          ),
          if (_loadingDevices)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: LinearProgressIndicator(minHeight: 2),
            )
          else if (_deviceId == null)
            MozeV070Empty(
              icon: Icons.devices_outlined,
              title: mozeV070Label(
                  context, 'No paired Mac selected', '还没有已配对 Mac'),
              message: _deviceError ??
                  mozeV070Label(
                    context,
                    'Pair a Mac in Devices & Pairing first. Pairing alone does not grant file access; enable File transfer on the Mac for this device.',
                    '请先在“设备与配对”连接 Mac。仅配对不代表允许传文件，还需要在 Mac 的远程访问设置中为本设备开启“文件传输”。',
                  ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
              child: SegmentedButton<String>(
                key: const ValueKey('v070-delegation-mode'),
                segments: [
                  ButtonSegment(
                    value: 'download',
                    icon: const Icon(Icons.download_for_offline_outlined,
                        size: 17),
                    label:
                        Text(mozeV070Label(context, 'Mac → phone', 'Mac → 手机')),
                  ),
                  ButtonSegment(
                    value: 'upload',
                    icon: const Icon(Icons.note_add_outlined, size: 17),
                    label: Text(mozeV070Label(
                        context, 'Phone → Mac checklist', '手机 → Mac 清单')),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (v) => setState(() {
                  _mode = v.first;
                  _actionError = null;
                  _prepError = null;
                }),
              ),
            ),
            if (_devicePlans.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in _devicePlans)
                      ActionChip(
                        key: ValueKey('v070-delegation-plan-${p.id}'),
                        avatar: Icon(
                          p.status == 'done'
                              ? Icons.check_circle_outline
                              : p.status == 'failed' ||
                                      p.status == 'needsVerify'
                                  ? Icons.error_outline
                                  : Icons.devices_other_outlined,
                          size: 16,
                        ),
                        label: Text(
                          '${p.title} · ${p.status}',
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: () => unawaited(_openPlan(p)),
                      ),
                  ],
                ),
              ),
            if (_mode == 'download')
              ..._downloadBody(context, plan)
            else
              ..._uploadBody(context, plan),
          ],
        ],
      ),
    );
  }

  Widget _deviceSelector(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final itemIds = _computers.map((c) => '${c['id'] ?? ''}').toList();
    final current = _deviceId;
    final hasCurrent = current != null && current.isNotEmpty;
    return MozeV070IslandSurface(
      tone: MozeV070IslandTone.subtle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(
              _deviceOnline
                  ? Icons.laptop_mac_rounded
                  : Icons.computer_outlined,
              size: 20,
              color: _deviceOnline ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                hasCurrent
                    ? '${_deviceLabel ?? current} · ${_deviceOnline ? mozeV070Label(context, "online", "在线") : mozeV070Label(context, "status not verified", "状态未核实")}'
                    : mozeV070Label(
                        context, 'Choose a paired Mac', '选择已配对 Mac'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (_computers.length > 1)
              PopupMenuButton<String>(
                tooltip: mozeV070Label(context, 'Choose Mac', '选择 Mac'),
                onSelected: (id) {
                  final row = _computers
                      .where((r) => '${r['id'] ?? ''}' == id)
                      .firstOrNull;
                  setState(() {
                    _deviceId = id;
                    _deviceLabel =
                        row == null ? null : '${row['label'] ?? 'Mac'}';
                    _deviceOnline = row?['online'] == true;
                    _preferredDeviceTip = null;
                    _deviceCapabilities = const {};
                    _capabilityError = null;
                    _loadingCapabilities = false;
                    _planId = null;
                    _prepPlanId = null;
                    _selectedCandidateId = null;
                    _candidates = const [];
                    _uploadedMaterials = const [];
                    _prepLocation = null;
                    _prepLocalDocId = null;
                  });
                  unawaited(_loadDeviceCapabilities());
                  unawaited(_refreshCandidates());
                },
                itemBuilder: (_) => [
                  for (final row in _computers)
                    if (itemIds.contains('${row['id'] ?? ''}'))
                      PopupMenuItem(
                        value: '${row['id'] ?? ''}',
                        child: Text(
                          '${row['label'] ?? 'Mac'} · ${row['online'] == true ? mozeV070Label(context, "online", "在线") : mozeV070Label(context, "offline", "离线")}',
                        ),
                      ),
                ],
              ),
          ]),
          if (_preferredDeviceTip != null) ...[
            const SizedBox(height: 5),
            Text(
              _preferredDeviceTip!,
              key: const ValueKey('v070-delegation-preferred-device'),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                  ),
            ),
          ],
          const SizedBox(height: 4),
          Text(
            mozeV070Label(
              context,
              'Per-device file permission is required. Pairing, remote control and assistant execution do not grant file access to each other.',
              '传文件需单独授权。配对或开启远控不会自动授权。',
            ),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (_deviceError != null) ...[
            const SizedBox(height: 4),
            Text(_deviceError!, style: TextStyle(color: scheme.error)),
          ],
          if (_deviceId != null) ...[
            const SizedBox(height: 7),
            if (_loadingCapabilities)
              const LinearProgressIndicator(minHeight: 2)
            else if (_capabilityError != null)
              Padding(
                key: const ValueKey('v070-delegation-capabilities-error'),
                padding: const EdgeInsets.only(top: 2),
                child: MozeV070InlineNotice(
                  message: _capabilityError!,
                  error: true,
                ),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  MozeV070StatusPill(
                    label: mozeV070Label(context, 'Paired', '已配对'),
                    tone: _deviceCapabilities.contains('pair')
                        ? MozeTone.active
                        : MozeTone.attention,
                    icon: Icons.link_rounded,
                  ),
                  MozeV070StatusPill(
                    label: mozeV070Label(context, 'File transfer', '文件传输'),
                    tone: _deviceCapabilities.contains('transferFile')
                        ? MozeTone.active
                        : MozeTone.attention,
                    icon: Icons.swap_horiz_rounded,
                  ),
                  MozeV070StatusPill(
                    label: mozeV070Label(context, 'Assistant files', '助手文件'),
                    tone: _deviceCapabilities.contains('assistantFiles')
                        ? MozeTone.active
                        : MozeTone.attention,
                    icon: Icons.auto_awesome_motion_outlined,
                  ),
                ],
              ),
            if (!_loadingCapabilities &&
                _capabilityError == null &&
                _capabilityProblem() != null) ...[
              const SizedBox(height: 6),
              Padding(
                key: const ValueKey('v070-delegation-capability-gap'),
                padding: EdgeInsets.zero,
                child: MozeV070InlineNotice(
                  message: _capabilityProblem()!,
                  error: true,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  List<Widget> _downloadBody(BuildContext context, MozeDelegationPlan? plan) {
    final scheme = Theme.of(context).colorScheme;
    final destination = _fileDestinationPreview();
    final storedDestination = plan?.receipts['selected_destination'];
    final destinationChanged = plan != null &&
        storedDestination != null &&
        storedDestination != destination.token;
    final needsReconfirm = plan != null &&
        (plan.status == 'awaitingUser' ||
            plan.steps.any((s) => s.needsReconfirm) ||
            destinationChanged);
    final needsVerify = plan != null &&
        (plan.status == 'needsVerify' ||
            plan.steps.any(
                (s) => s.status == MozeDelegationStepStatus.awaitingVerify));
    final focusCandidate = _candidates
        .where((c) => c.id == (_selectedCandidateId ?? plan?.selectedFileId))
        .firstOrNull;
    return [
      MozeV070Section(
        title: mozeV070Label(context, '1 · Find candidate files on the Mac',
            '1   选择 Mac 上的文件'),
        subtitle: mozeV070Label(
          context,
          'Only the Mac directory the person chose is searched. Same-name files stay as separate versions.',
          '仅搜索 Mac 共享目录，同名文件会分开显示。',
        ),
        children: [
          Row(children: [
            Expanded(
              child: TextField(
                key: const ValueKey('v070-delegation-filter'),
                controller: _filter,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) =>
                    _loadingCandidates ? null : unawaited(_refreshCandidates()),
                decoration: InputDecoration(
                  hintText: mozeV070Label(
                      context, 'File name contains (optional)', '文件名包含（可选）'),
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  filled: true,
                  isDense: true,
                  fillColor: SurfaceLevel.card.colorOf(scheme),
                  border: AppShape.input.copyWith(
                    borderRadius: AppRadius.full,
                    borderSide: BorderSide.none,
                  ),
                  enabledBorder: AppShape.input.copyWith(
                    borderRadius: AppRadius.full,
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: AppShape.input.copyWith(
                    borderRadius: AppRadius.full,
                    borderSide: BorderSide(color: scheme.primary, width: 1.5),
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              key: const ValueKey('v070-delegation-list'),
              style: FilledButton.styleFrom(
                shape: AppShape.full,
                minimumSize: const Size(48, 46),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              onPressed: _loadingCandidates ? null : _refreshCandidates,
              child: Text(mozeV070Label(context, 'List files', '列出文件')),
            ),
          ]),
          if (defaultTargetPlatform == TargetPlatform.macOS)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const ValueKey('v070-delegation-pick-share-dir'),
                  onPressed: () => _pickMacDirectory('share'),
                  icon: const Icon(Icons.folder_open_outlined, size: 17),
                  label: Text(mozeV070Label(context,
                      'Choose shared directory on Mac', '在 Mac 选择共享目录')),
                ),
              ),
            ),
          if (_listLabel != null)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                mozeV070Label(context, 'Shared direction: $_listLabel',
                    '共享目录：$_listLabel'),
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ),
          if (_listError != null)
            Padding(
              key: const ValueKey('v070-delegation-list-error'),
              padding: const EdgeInsets.only(top: 8),
              child: MozeV070InlineNotice(
                message: _listError!,
                error: true,
              ),
            ),
          if (_loadingCandidates)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (!_loadingCandidates && _listError == null && _candidates.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                mozeV070Label(
                  context,
                  'No matching candidates in the selected Mac directory. Choose the directory on the Mac first, or change the filter.',
                  '选定 Mac 目录里没有匹配文件。请先在 Mac 选择共享目录，或修改筛选。',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          for (final c in _candidates) _candidateCard(context, c),
        ],
      ),
      MozeV070Section(
        title: mozeV070Label(context,
            '2 · Check the selected version and confirm', '2   确认文件和去向'),
        children: [
          if (plan == null)
            MozeV070IslandSurface(
              tone: MozeV070IslandTone.subtle,
              child: Text(
                mozeV070Label(
                  context,
                  'Choose one candidate above, then prepare the transfer plan. Nothing is transferred yet.',
                  '选好文件后，在这里核对版本和接收位置。确认前不会传输。',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            )
          else
            _planTimeline(context, plan),
          if(plan!=null || focusCandidate!=null) const SizedBox(height: 8),
          if(plan!=null || focusCandidate!=null) MozeV070IslandSurface(
            key: const ValueKey('v070-delegation-confirm-summary'),
            tone: destinationChanged || plan?.status == 'awaitingUser'
                ? MozeV070IslandTone.attention
                : MozeV070IslandTone.subtle,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  mozeV070Label(
                    context,
                    'Check this single action before it runs',
                    '核对传输信息',
                  ),
                  style: Theme.of(context)
                      .textTheme
                      .labelLarge
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 5),
                Text(
                  focusCandidate == null
                      ? mozeV070Label(
                          context,
                          'Read: choose one file version above. Nothing is read or sent yet.',
                          '读取：请先在上方选定 1 份文件版本；此时不会读取或发送。',
                        )
                      : mozeV070Label(
                          context,
                          'Read: ${focusCandidate.name} · ${focusCandidate.version.length > 16 ? "${focusCandidate.version.substring(0, 16)}…" : focusCandidate.version} · ${mozeV070Bytes(focusCandidate.bytes)} · only this Mac',
                          '读取：${focusCandidate.name} · ${focusCandidate.version.length > 16 ? "${focusCandidate.version.substring(0, 16)}…" : focusCandidate.version} · ${mozeV070Bytes(focusCandidate.bytes)} · 仅这台 Mac',
                        ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 2),
                Text(
                  mozeV070Label(
                    context,
                    'Send to: ${_deviceLabel ?? "selected Mac"} → this phone · ${destination.label}',
                    '发往：${_deviceLabel ?? "选定 Mac"} → 本机手机 · ${destination.label}',
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 2),
                Text(
                  destination.source.trim().isEmpty
                      ? mozeV070Label(
                          context,
                          'Destination uses the default app inbox/task rule.',
                          '去向采用默认的应用收件箱/任务规则。',
                        )
                      : mozeV070Label(
                          context,
                          'Destination source: ${destination.source}',
                          '去向来源：${destination.source}',
                        ),
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
                const SizedBox(height: 2),
                Text(
                  mozeV070Label(
                    context,
                    'Scope: 1 file · one request · same-name files are kept, never overwritten.',
                    '范围：1 份文件 · 单次请求 · 同名文件保留两份，不覆盖原文件。',
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (destinationChanged) ...[
                  const SizedBox(height: 5),
                  Text(
                    mozeV070Label(
                      context,
                      'Your file destination preference changed after selection. Reconfirm this file version before sending.',
                      '选择后你的文件去向偏好发生了变化。发送前请重新确认这一份文件版本。',
                    ),
                    key: const ValueKey('v070-delegation-destination-changed'),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.error),
                  ),
                ] else if (plan != null &&
                    (plan.status == 'awaitingUser' ||
                        plan.steps.any((s) => s.needsReconfirm))) ...[
                  const SizedBox(height: 5),
                  Text(
                    mozeV070Label(
                      context,
                      'The file version, target directory, recipient or confirmed input changed. Old confirmation is invalid and must be renewed.',
                      '文件版本、目标目录、接收设备或确认输入已变化，旧确认失效，需要重新确认。',
                    ),
                    key: const ValueKey('v070-delegation-reconfirm-required'),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.error),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (_selectedCandidateId != null &&
                  (plan == null ||
                      plan.selectedFileId != _selectedCandidateId ||
                      needsReconfirm))
                FilledButton.tonal(
                  key: const ValueKey('v070-delegation-select'),
                  onPressed: _sending ? null : _prepareTransfer,
                  child: Text(mozeV070Label(
                      context,
                      needsReconfirm
                          ? 'Reconfirm this file version'
                          : 'Use this one for transfer',
                      needsReconfirm ? '重新确认这一份' : '用这一份准备传输')),
                ),
              if (plan != null)
                FilledButton.icon(
                  key: const ValueKey('v070-delegation-send'),
                  onPressed: _sending ||
                          plan.paused ||
                          plan.status == 'cancelled' ||
                          plan.selectedFileId == null ||
                          needsReconfirm ||
                          needsVerify
                      ? null
                      : _sendSelected,
                  icon: _sending
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_to_mobile_outlined, size: 18),
                  label: Text(mozeV070Label(context,
                      'Transfer this one file to phone', '把这 1 份传到手机')),
                ),
              if (needsVerify)
                OutlinedButton.icon(
                  key: const ValueKey('v070-delegation-verify'),
                  onPressed: _sending ? null : () => _verifyDownload(plan.id),
                  icon: const Icon(Icons.verified_outlined, size: 17),
                  label: Text(mozeV070Label(context,
                      'Verify existing output (read-only)', '只读核对已有结果')),
                ),
            ],
          ),
          if (_actionError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _actionError!,
                key: const ValueKey('v070-delegation-error'),
                style: TextStyle(color: scheme.error),
              ),
            ),
          if (plan != null) ..._downloadReceipt(context, plan),
        ],
      ),
    ];
  }

  Widget _candidateCard(
      BuildContext context, MozeDelegationCandidate candidate) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _selectedCandidateId == candidate.id;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final sameName = _candidates
        .where((c) => c.name == candidate.name)
        .toList(growable: false)
      ..sort((a, b) => b.modifiedMs.compareTo(a.modifiedMs));
    final versionRank = sameName.indexWhere((c) => c.id == candidate.id) + 1;
    final selectedPeer = _selectedCandidateId == null
        ? null
        : _candidates
            .where((c) => c.id == _selectedCandidateId && c.id != candidate.id)
            .firstOrNull;
    String? versionDifference;
    if (selectedPeer != null && selectedPeer.name == candidate.name) {
      final sameDigest = candidate.digest != null &&
          selectedPeer.digest != null &&
          candidate.digest == selectedPeer.digest;
      if (sameDigest) {
        versionDifference = mozeV070Label(
          context,
          'Same digest as the selected version',
          '与所选版本摘要相同',
        );
      } else {
        final newer = candidate.modifiedMs > selectedPeer.modifiedMs;
        final minuteDelta =
            ((candidate.modifiedMs - selectedPeer.modifiedMs).abs() / 60000)
                .round();
        versionDifference =
            '${mozeV070Label(context, newer ? "Newer than selected" : "Older than selected", newer ? "比所选版本更新" : "比所选版本更旧")}'
            '${minuteDelta > 0 ? " · $minuteDelta${mozeV070Label(context, " min", " 分钟")}" : ""}'
            ' · ${candidate.bytes != selectedPeer.bytes ? mozeV070Label(context, "size differs", "大小不同") : mozeV070Label(context, "same size, different digest", "大小相同但摘要不同")}';
      }
    }
    final sourceDevice = (_deviceLabel ?? _deviceId ?? '').trim();
    final pathLeaf = candidate.path
            .replaceAll('\\', '/')
            .split('/')
            .where((part) => part.isNotEmpty)
            .lastOrNull ??
        candidate.name;
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: InkWell(
        key: ValueKey('v070-delegation-candidate-${candidate.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() {
          _selectedCandidateId = candidate.id;
          _actionError = null;
        }),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: selected
                ? scheme.primaryContainer.withValues(alpha: 0.5)
                : SurfaceLevel.card.colorOf(scheme),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? scheme.primary.withValues(alpha: .6)
                  : scheme.outlineVariant.withValues(alpha: .55),
            ),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(
              candidate.name.toLowerCase().endsWith('.pdf')
                  ? Icons.picture_as_pdf_outlined
                  : Icons.insert_drive_file_outlined,
              size: 20,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(candidate.name,
                      style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (sourceDevice.isNotEmpty)
                        mozeV070Label(context, 'From $sourceDevice',
                            '来源设备 $sourceDevice'),
                      mozeV070Label(context, '…/$pathLeaf', '路径末段 …/$pathLeaf'),
                      mozeV070DateTimeText(candidate.modifiedMs, tz),
                      mozeV070Bytes(candidate.bytes),
                    ].join(' · '),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  Text(
                    candidate.path,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 6,
                    runSpacing: 3,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      MozeV070StatusPill(
                        label: sameName.length > 1
                            ? mozeV070Label(
                                context,
                                'Same-name version $versionRank/${sameName.length}',
                                '同名版本 $versionRank/${sameName.length}',
                              )
                            : mozeV070Label(context, 'Only version', '唯一版本'),
                        tone: sameName.length > 1
                            ? MozeTone.attention
                            : MozeTone.neutral,
                      ),
                      Text(
                        '${mozeV070Label(context, "Version", "版本")}: ${candidate.version.length > 16 ? "${candidate.version.substring(0, 16)}…" : candidate.version}'
                        '${candidate.digest != null ? " · SHA-256" : ""}',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ],
                  ),
                  if (versionDifference != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      versionDifference,
                      key: ValueKey('v070-delegation-diff-${candidate.id}'),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: scheme.primary,
                          ),
                    ),
                  ],
                ],
              ),
            ),
            Radio<bool>(
              value: true,
              groupValue: selected,
              onChanged: (_) =>
                  setState(() => _selectedCandidateId = candidate.id),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _planTimeline(BuildContext context, MozeDelegationPlan plan) {
    final scheme = Theme.of(context).colorScheme;
    return MozeV070IslandSurface(
      tone: plan.status == 'failed' || plan.status == 'needsVerify'
          ? MozeV070IslandTone.error
          : MozeV070IslandTone.subtle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(
              child: Text(
                plan.title,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            MozeV070StatusPill(
              label: plan.paused
                  ? mozeV070Label(context, 'Paused', '已暂停')
                  : mozeV070Label(context, plan.status, plan.status),
              tone: plan.status == 'done'
                  ? MozeTone.active
                  : plan.status == 'failed' || plan.status == 'needsVerify'
                      ? MozeTone.error
                      : MozeTone.neutral,
            ),
          ]),
          const SizedBox(height: 8),
          for (final step in plan.steps)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child:
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(
                  step.status == MozeDelegationStepStatus.done
                      ? Icons.check_circle_outline
                      : step.status == MozeDelegationStepStatus.failed
                          ? Icons.error_outline
                          : step.status == MozeDelegationStepStatus.running
                              ? Icons.sync_rounded
                              : Icons.radio_button_unchecked,
                  size: 17,
                  color:
                      MozeStyle.color(context, mozeV070StepTone(step.status)),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(step.title,
                          style: Theme.of(context).textTheme.bodySmall),
                      Text(
                        '${step.deviceId} · ${mozeV070StepStatusLabel(context, step.status)}'
                        '${step.attempts > 0 ? " · ${step.attempts} attempt(s)" : ""}'
                        '${step.error != null && step.error!.isNotEmpty ? " · ${step.error}" : ""}',
                        style: Theme.of(context)
                            .textTheme
                            .labelSmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                if (step.optional &&
                    step.status != MozeDelegationStepStatus.done &&
                    step.status != MozeDelegationStepStatus.skipped &&
                    step.status != MozeDelegationStepStatus.cancelled)
                  TextButton(
                    key: ValueKey('v070-delegation-skip-${step.id}'),
                    onPressed: () => unawaited(
                      _controller
                          .transition(
                        widget.workspaceScope,
                        plan.id,
                        MozeDelegationEvent(
                          kind: 'skip',
                          stepId: step.id,
                        ),
                      )
                          .then((result) {
                        if (mounted && context.mounted && result != null) {
                          mozeV070Report(context, result.note);
                        }
                      }),
                    ),
                    child: Text(mozeV070Label(context, 'Skip', '跳过')),
                  ),
              ]),
            ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              if (!plan.paused &&
                  plan.status != 'done' &&
                  plan.status != 'cancelled')
                TextButton(
                  key: const ValueKey('v070-delegation-pause'),
                  onPressed: () => _planAction('pause'),
                  child: Text(
                      mozeV070Label(context, 'Pause future steps', '暂停后续步骤')),
                ),
              if (plan.paused)
                TextButton(
                  key: const ValueKey('v070-delegation-resume'),
                  onPressed: () => _planAction('resume'),
                  child: Text(mozeV070Label(context, 'Resume', '继续')),
                ),
              if (plan.status != 'done' && plan.status != 'cancelled')
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    plan.status == 'expired'
                        ? mozeV070Label(context, 'Expired: no further steps will run', '已过期：不会再执行新步骤，请重新发起委托')
                        : plan.effectiveExpiresAtMs == null
                            ? mozeV070Label(context, 'No expiry set on this legacy delegation (does not auto-expire)', '该旧委托未设置截止期限（不会自动过期）')
                            : mozeV070Label(context, 'Expires at ${_expiryTimeText(plan.effectiveExpiresAtMs!)} if still unfinished', '未完成前过期时间：${_expiryTimeText(plan.effectiveExpiresAtMs!)}（过期自动停止）'),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              if (plan.status != 'done' && plan.status != 'cancelled' && plan.status != 'expired')
                TextButton(
                  key: const ValueKey('v070-delegation-cancel'),
                  onPressed: () => _planAction('cancel'),
                  child: Text(mozeV070Label(
                      context, 'Cancel remaining steps', '取消未执行步骤')),
                ),
              if (plan.steps
                  .any((s) => s.status == MozeDelegationStepStatus.failed))
                TextButton(
                  key: const ValueKey('v070-delegation-retry'),
                  onPressed: () {
                    final failed = plan.steps
                        .where(
                            (s) => s.status == MozeDelegationStepStatus.failed)
                        .firstOrNull;
                    if (failed != null) {
                      unawaited(_controller
                          .transition(
                        widget.workspaceScope,
                        plan.id,
                        MozeDelegationEvent(kind: 'retry', stepId: failed.id),
                      )
                          .then((r) {
                        if (mounted && context.mounted && r != null)
                          mozeV070Report(context, r.note);
                      }));
                    }
                  },
                  child: Text(
                      mozeV070Label(context, 'Retry failed step', '只重试失败一步')),
                ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _downloadReceipt(BuildContext context, MozeDelegationPlan plan) {
    final verify = plan.steps.where((s) => s.id == 'verify').firstOrNull;
    final transfer = plan.steps.where((s) => s.id == 'transfer').firstOrNull;
    final path = verify?.resultLocation ?? transfer?.resultLocation;
    if (transfer?.status != MozeDelegationStepStatus.done || path == null) {
      return const [];
    }
    final opened = _controller.wasOpened(path);
    final name = plan.receipts['selected_name'] ?? path.split('/').last;
    final bytes = int.tryParse(plan.receipts['selected_bytes'] ?? '') ?? 0;
    final sha = verify?.digest ?? transfer?.digest ?? '';
    final scheme = Theme.of(context).colorScheme;
    return [
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: MozeV070IslandSurface(
          key: const ValueKey('v070-delegation-receipt'),
          tone: MozeV070IslandTone.subtle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Icon(
                  opened
                      ? Icons.open_in_new_rounded
                      : Icons.inventory_2_outlined,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    opened
                        ? mozeV070Label(
                            context, 'Phone received · opened', '手机已收到 · 已打开')
                        : mozeV070Label(context,
                            'Phone received · not opened yet', '手机已收到，尚未打开'),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ]),
              const SizedBox(height: 5),
              Text(
                '$name · ${bytes > 0 ? mozeV070Bytes(bytes) : mozeV070Label(context, "size not recorded", "未记录大小")}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (sha.isNotEmpty)
                SelectableText(
                  'SHA-256 $sha',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              if (plan.receipts['file_destination'] == 'inbox')
                Text(
                  mozeV070Label(
                    context,
                    'Saved in App inbox${plan.receipts['file_destination_source'] == null ? "" : " · ${plan.receipts['file_destination_source']}"}',
                    '保存在应用收件箱${plan.receipts['file_destination_source'] == null ? "" : " · ${plan.receipts['file_destination_source']}"}',
                  ),
                  style: Theme.of(context).textTheme.labelSmall,
                )
              else if (plan.receipts['file_destination'] == 'task')
                Text(
                  mozeV070Label(
                    context,
                    'Saved in Delegation task folder${plan.receipts['file_destination_source'] == null ? "" : " · ${plan.receipts['file_destination_source']}"}',
                    '保存在委托任务文件夹${plan.receipts['file_destination_source'] == null ? "" : " · ${plan.receipts['file_destination_source']}"}',
                  ),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.tonalIcon(
                    key: const ValueKey('v070-delegation-open'),
                    onPressed: () => unawaited(_openPath(path)),
                    icon: const Icon(Icons.open_in_new_rounded, size: 17),
                    label: Text(mozeV070Label(context, 'Open', '打开')),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('v070-delegation-locate'),
                    onPressed: () =>
                        unawaited(_openPath(path, action: 'locate')),
                    icon: const Icon(Icons.folder_open_outlined, size: 17),
                    label: Text(mozeV070Label(context, 'Locate', '定位')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _uploadBody(BuildContext context, MozeDelegationPlan? plan) {
    final scheme = Theme.of(context).colorScheme;
    final prepNeedsReconfirm = plan != null &&
        (plan.status == 'awaitingUser' ||
            plan.steps.any((s) => s.needsReconfirm));
    final prepNeedsVerify = plan != null &&
        (plan.status == 'needsVerify' ||
            plan.steps.any((s) =>
                s.id == 'createChecklist' &&
                s.status == MozeDelegationStepStatus.awaitingVerify));
    return [
      MozeV070Section(
        title:
            mozeV070Label(context, '1 · Notice and materials', '1 · 会议通知与材料'),
        subtitle: mozeV070Label(
          context,
          'This flow works without a paid model. Missing fields stay visible and never trigger a wider search.',
          '无付费模型也能按结构化字段运行。缺项会保留显示，不会擅自扩大搜索范围。',
        ),
        children: [
          if (plan?.receipts['draft_only'] == 'true')
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: MozeV070StatusPill(
                label: mozeV070Label(
                  context,
                  'Local draft · not sent to Mac yet',
                  '本机草稿 · 尚未发送到 Mac',
                ),
                tone: MozeTone.attention,
                icon: Icons.save_outlined,
              ),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('v070-delegation-use-draft'),
                onPressed: _creatingPrep ? null : _pickSourceDraft,
                icon: const Icon(Icons.article_outlined, size: 17),
                label: Text(
                    mozeV070Label(context, 'Use an existing draft', '从现有草案带入')),
              ),
              if (defaultTargetPlatform == TargetPlatform.macOS)
                OutlinedButton.icon(
                  key: const ValueKey('v070-delegation-pick-prep-dir'),
                  onPressed: () => _pickMacDirectory('prepDoc'),
                  icon: const Icon(Icons.create_new_folder_outlined, size: 17),
                  label: Text(mozeV070Label(context,
                      'Choose Mac checklist directory', '在 Mac 选择清单目录')),
                ),
            ],
          ),
          const SizedBox(height: 8),
          MozeV070EditableField(
            key: const ValueKey('v070-delegation-notice-title'),
            controller: _noticeTitle,
            label: mozeV070Label(context, 'Notice title', '会议通知标题'),
          ),
          const SizedBox(height: 8),
          MozeV070EditableField(
            key: const ValueKey('v070-delegation-notice-body'),
            controller: _noticeBody,
            label: mozeV070Label(context, 'Notice text / agenda', '会议通知原文/议程'),
            maxLines: 4,
          ),
          const SizedBox(height: 8),
          MozeV070EditableField(
            key: const ValueKey('v070-delegation-missing'),
            controller: _missingFields,
            label: mozeV070Label(
                context, 'Missing fields (comma-separated)', '仍缺信息（逗号分隔）'),
          ),
          const SizedBox(height: 8),
          MozeV070EditableField(
            key: const ValueKey('v070-delegation-target-dir'),
            controller: _targetDirLabel,
            label: mozeV070Label(
                context, 'Mac target directory label', 'Mac 目标目录标签'),
          ),
          const SizedBox(height: 10),
          MozeV070IslandSurface(
            tone: MozeV070IslandTone.subtle,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  mozeV070Label(
                      context, 'Materials sent to the Mac', '已交到 Mac 的材料'),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 5),
                if (_uploadedMaterials.isEmpty)
                  Text(
                    mozeV070Label(
                      context,
                      'No materials uploaded by this flow yet. You can still create a checklist that lists the missing materials.',
                      '此流程还没有上传材料；仍可生成一份列出缺项的清单。',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  )
                else
                  for (var i = 0; i < _uploadedMaterials.length; i++)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${_uploadedMaterials[i]['name'] ?? '材料'} · ${_uploadedMaterials[i]['bytes'] is num ? mozeV070Bytes((_uploadedMaterials[i]['bytes'] as num).toInt()) : ''}'
                            '${_uploadedMaterials[i]['sha256'] is String ? " · ${(_uploadedMaterials[i]['sha256'] as String).substring(0, 8)}…" : ""}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        IconButton(
                          key: ValueKey('v070-delegation-remove-material-$i'),
                          tooltip: mozeV070Label(context,
                              'Remove from this delegation', '从这次委托移除'),
                          visualDensity: VisualDensity.compact,
                          onPressed: _creatingPrep || _uploadingMaterials
                              ? null
                              : () => unawaited(_removeUploadedMaterial(i)),
                          icon: const Icon(Icons.close_rounded, size: 17),
                        ),
                      ],
                    ),
                const SizedBox(height: 7),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    key: const ValueKey('v070-delegation-upload-materials'),
                    onPressed: _uploadingMaterials || _creatingPrep
                        ? null
                        : () => unawaited(_uploadMaterials()),
                    icon: _uploadingMaterials
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.upload_file_outlined, size: 17),
                    label: Text(mozeV070Label(context,
                        'Choose & upload phone materials', '选择手机材料并上传承诺')),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (plan != null && prepNeedsReconfirm)
                FilledButton.tonalIcon(
                  key: const ValueKey('v070-delegation-prep-reconfirm'),
                  onPressed: _creatingPrep
                      ? null
                      : () => unawaited(_reconfirmPrep(plan)),
                  icon: const Icon(Icons.rule_rounded, size: 17),
                  label: Text(mozeV070Label(
                    context,
                    'Reconfirm current inputs and directory',
                    '重新确认当前输入与目录',
                  )),
                ),
              FilledButton.tonal(
                key: const ValueKey('v070-delegation-preview'),
                onPressed:
                    _creatingPrep ? null : () => unawaited(_buildPreview()),
                child: Text(mozeV070Label(
                    context, 'Build editable checklist preview', '生成可编辑清单预览')),
              ),
              FilledButton(
                key: const ValueKey('v070-delegation-prep-create'),
                onPressed:
                    _creatingPrep || prepNeedsReconfirm || prepNeedsVerify
                        ? null
                        : () => unawaited(_executePrep()),
                child: _creatingPrep
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(mozeV070Label(
                        context, 'Create checklist on Mac', '在 Mac 新建会前清单')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('v070-delegation-save-draft'),
                onPressed:
                    _creatingPrep ? null : () => unawaited(_savePrepDraft()),
                icon: const Icon(Icons.save_outlined, size: 17),
                label: Text(
                    mozeV070Label(context, 'Save local draft only', '仅保存本机草稿')),
              ),
            ],
          ),
          if (_prepError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _prepError!,
                key: const ValueKey('v070-delegation-prep-error'),
                style: TextStyle(color: scheme.error),
              ),
            ),
        ],
      ),
      MozeV070Section(
        title: mozeV070Label(context, '2 · Editable preview', '2 · 可编辑清单预览'),
        subtitle: mozeV070Label(
          context,
          'This is the exact Markdown sent to the Mac. Edit it before the final confirmation.',
          '这里就是将要发给 Mac 的 Markdown 内容，最终确认前可以直接修改。',
        ),
        children: [
          TextField(
            key: const ValueKey('v070-delegation-doc-preview'),
            controller: _docPreview,
            minLines: 6,
            maxLines: 14,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: mozeV070Label(context,
                  'Build a preview from the notice above', '点击上方按钮生成清单预览'),
            ),
          ),
          if (plan != null && (prepNeedsVerify || prepNeedsReconfirm)) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const ValueKey('v070-delegation-prep-verify'),
                onPressed: _creatingPrep || prepNeedsReconfirm
                    ? null
                    : () => unawaited(_verifyPrep(plan)),
                icon: const Icon(Icons.verified_outlined, size: 17),
                label: Text(mozeV070Label(
                  context,
                  prepNeedsReconfirm
                      ? 'Reconfirm inputs before verifying'
                      : 'Verify existing Mac output (read-only)',
                  prepNeedsReconfirm ? '请先重新确认输入后再核对' : '只读核对 Mac 上已有结果',
                )),
              ),
            ),
          ],
          if (_prepLocation != null) ...[
            const SizedBox(height: 10),
            MozeV070IslandSurface(
              key: const ValueKey('v070-delegation-prep-receipt'),
              tone: MozeV070IslandTone.subtle,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    mozeV070Label(
                        context,
                        'Mac created and verified the checklist',
                        'Mac 已新建并回读核对清单'),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    _prepLocation!,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  if (_prepSha != null && _prepSha!.isNotEmpty)
                    SelectableText(
                      'SHA-256 $_prepSha · ${_prepBytes > 0 ? mozeV070Bytes(_prepBytes) : ""}',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      if (_prepLocalDocId != null)
                        FilledButton.tonalIcon(
                          key: const ValueKey('v070-delegation-open-local-doc'),
                          onPressed: () => unawaited(_openLocalPrepDoc()),
                          icon: const Icon(Icons.edit_document, size: 17),
                          label: Text(mozeV070Label(context,
                              'Open local editable copy', '打开本机可编辑副本')),
                        ),
                      if (defaultTargetPlatform == TargetPlatform.macOS)
                        OutlinedButton.icon(
                          onPressed: () => unawaited(
                              _openPath(_prepLocation!, action: 'locate')),
                          icon:
                              const Icon(Icons.folder_open_outlined, size: 17),
                          label: Text(mozeV070Label(
                              context, 'Locate Mac file', '定位 Mac 文件')),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (plan != null) ...[
            const SizedBox(height: 8),
            _planTimeline(context, plan),
          ],
        ],
      ),
    ];
  }
}

/// Compact in-place delegation progress used by the chat composer and task
/// header. It appears only when a plan exists, keeps one line when collapsed,
/// and expands the same surface instead of opening another floating panel.
class MozeV070DelegationIsland extends StatefulWidget {
  const MozeV070DelegationIsland({
    super.key,
    required this.workspaceScope,
    this.onOpenPage,
    this.margin = EdgeInsets.zero,
  });

  final String workspaceScope;
  final VoidCallback? onOpenPage;
  final EdgeInsetsGeometry margin;

  @override
  State<MozeV070DelegationIsland> createState() =>
      _MozeV070DelegationIslandState();
}

class _MozeV070DelegationIslandState extends State<MozeV070DelegationIsland> {
  final _store = MozeAssistant700Store.shared;
  final _controller = MozeV070DelegationController.shared;
  final _islands = MozeV070IslandCoordinator.shared;
  String? _busyPlanId;
  String? _error;
  String get _islandId => 'delegation:${widget.workspaceScope}';
  bool get _expanded => _islands.isActive(_islandId);

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _controller.addListener(_changed);
    _islands.addListener(_changed);
    _islands.register(_islandId);
    unawaited(_store.ensureLoaded(widget.workspaceScope));
  }

  @override
  void didUpdateWidget(covariant MozeV070DelegationIsland oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspaceScope != widget.workspaceScope) {
      _islands.unregister('delegation:${oldWidget.workspaceScope}');
      _islands.register(_islandId);
      _error = null;
      unawaited(_store.ensureLoaded(widget.workspaceScope));
    }
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    _controller.removeListener(_changed);
    _islands.removeListener(_changed);
    _islands.unregister(_islandId);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (_plan() == null && _expanded) {
      _islands.close(_islandId);
      return;
    }
    setState(() {});
  }

  int _priority(MozeDelegationPlan plan) {
    if (plan.status == 'needsVerify') return 0;
    if (plan.status == 'failed') return 1;
    if (plan.steps.any((s) =>
        s.status == MozeDelegationStepStatus.awaitingUser ||
        s.status == MozeDelegationStepStatus.running)) {
      return 2;
    }
    if (plan.status == 'paused' || plan.status == 'ready') return 3;
    if (plan.status == 'done') return 4;
    return 5;
  }

  MozeDelegationPlan? _plan() {
    final plans = _store
        .plansFor(widget.workspaceScope)
        .where((p) => p.status != 'cancelled')
        .toList(growable: false)
      ..sort((a, b) {
        final ap = _priority(a);
        final bp = _priority(b);
        if (ap != bp) return ap.compareTo(bp);
        return b.createdAtMs.compareTo(a.createdAtMs);
      });
    return plans.isEmpty ? null : plans.first;
  }

  MozeDelegationStep? _currentStep(MozeDelegationPlan plan) {
    for (final status in const [
      MozeDelegationStepStatus.awaitingVerify,
      MozeDelegationStepStatus.failed,
      MozeDelegationStepStatus.running,
      MozeDelegationStepStatus.awaitingUser,
      MozeDelegationStepStatus.ready,
      MozeDelegationStepStatus.pending,
    ]) {
      final hit = plan.steps.where((s) => s.status == status).firstOrNull;
      if (hit != null) return hit;
    }
    return plan.steps.isEmpty ? null : plan.steps.last;
  }

  String _deviceName(String deviceId) {
    if (deviceId == 'phone' || deviceId == 'this-device') {
      return mozeV070Label(context, 'This phone', '本机');
    }
    if (deviceId.startsWith('mac:')) {
      final id = deviceId.substring(4);
      return 'Mac · $id';
    }
    return deviceId;
  }

  Future<void> _transition(
    MozeDelegationPlan plan,
    String kind, {
    String? stepId,
  }) async {
    if (_busyPlanId != null) return;
    setState(() {
      _busyPlanId = plan.id;
      _error = null;
    });
    try {
      final res = await _controller.transition(
        widget.workspaceScope,
        plan.id,
        MozeDelegationEvent(kind: kind, stepId: stepId),
      );
      if (!mounted) return;
      if (res == null) {
        setState(() => _error = mozeV070Label(
            context, 'Another step is still running', '另一个步骤仍在执行'));
      } else {
        mozeV070Report(context, res.note);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = mozeV070FailureText(
            context, e, mozeV070Label(context, 'Could not update', '无法更新委托')));
      }
    } finally {
      if (mounted) setState(() => _busyPlanId = null);
    }
  }

  String _failureText(Map<String, Object?> res, String fallback) {
    final raw = res['error'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    final status = res['status'] ?? res['code'];
    if (status == 'permission' || status == 'file_revoked') {
      return mozeV070Label(
        context,
        'File transfer is not allowed for this Mac. Enable it in Remote access settings on the Mac.',
        '这台 Mac 尚未允许此设备传文件，请在 Mac 的远程访问设置中开启“文件传输”。',
      );
    }
    if (status == 'offline' || status == 'timeout') {
      return mozeV070Label(
        context,
        'The Mac is offline. Nothing was sent again; verify read-only after reconnecting.',
        'Mac 当前离线，没有重复发送；重新连接后再只读核对。',
      );
    }
    return fallback;
  }

  Future<void> _verify(MozeDelegationPlan plan) async {
    if (_busyPlanId != null) return;
    setState(() {
      _busyPlanId = plan.id;
      _error = null;
    });
    try {
      final isPrep = plan.steps.any((s) =>
          s.mode == MozeDelegationStepMode.createDoc ||
          s.mode == MozeDelegationStepMode.returnResult);
      final res = isPrep
          ? await _controller.verifyPrepDoc(widget.workspaceScope, plan.id)
          : await _controller.resumeVerify(widget.workspaceScope, plan.id);
      if (!mounted) return;
      if (res['ok'] == true) {
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            'Existing output verified read-only; nothing was sent again',
            '已只读核对已有结果，没有重复发送',
          ),
        );
      } else {
        setState(() => _error = _failureText(
              res,
              mozeV070Label(context, 'Could not verify yet', '暂时还无法核对'),
            ));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = mozeV070FailureText(
              context,
              e,
              mozeV070Label(context, 'Could not verify', '无法核对'),
            ));
      }
    } finally {
      if (mounted) setState(() => _busyPlanId = null);
    }
  }

  void _open() {
    final callback = widget.onOpenPage;
    if (callback != null) {
      callback();
      return;
    }
    unawaited(Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => MozeV070DelegationPage(
        workspaceScope: widget.workspaceScope,
      ),
    )));
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan();
    if (plan == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final step = _currentStep(plan);
    final index = step == null ? 0 : plan.steps.indexOf(step) + 1;
    final total = plan.steps.length;
    final needsVerify = plan.status == 'needsVerify' ||
        step?.status == MozeDelegationStepStatus.awaitingVerify;
    final failed = step?.status == MozeDelegationStepStatus.failed ||
        plan.status == 'failed';
    final done = plan.status == 'done' ||
        (plan.steps.isNotEmpty &&
            plan.steps.every((s) =>
                s.status == MozeDelegationStepStatus.done ||
                s.status == MozeDelegationStepStatus.skipped));
    final summary = done
        ? mozeV070Label(context, 'Completed · ${plan.title} · view receipt',
            '已完成 · ${plan.title} · 查看回执')
        : needsVerify
            ? mozeV070Label(
                context,
                'Needs read-only verification · ${step?.title ?? plan.title}',
                '待只读核对 · ${step?.title ?? plan.title}',
              )
            : failed
                ? mozeV070Label(
                    context,
                    'Step failed · ${step?.error ?? step?.title ?? plan.title}',
                    '步骤失败 · ${step?.error ?? step?.title ?? plan.title}',
                  )
                : mozeV070Label(
                    context,
                    '${step == null ? plan.title : _deviceName(step.deviceId)} · ${step?.title ?? plan.title} · step $index of $total',
                    '${step == null ? plan.title : _deviceName(step.deviceId)} · ${step?.title ?? plan.title} · 第 $index 步，共 $total 步',
                  );
    final resultLocation = plan.steps
        .map((s) => s.resultLocation)
        .whereType<String>()
        .where((p) => p.trim().isNotEmpty)
        .lastOrNull;
    final tone = needsVerify || failed
        ? MozeV070IslandTone.error
        : done
            ? MozeV070IslandTone.subtle
            : MozeV070IslandTone.attention;
    return Padding(
      padding: widget.margin,
      child: MozeV070IslandSurface(
        key: const ValueKey('v070-delegation-island'),
        tone: tone,
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: true,
              expanded: _expanded,
              label: summary,
              child: InkWell(
                key: const ValueKey('v070-delegation-island-toggle'),
                onTap: () => _islands.toggle(_islandId),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    child: Row(children: [
                      Icon(
                        done
                            ? Icons.task_alt_rounded
                            : needsVerify || failed
                                ? Icons.rule_rounded
                                : Icons.devices_rounded,
                        size: 18,
                        color: needsVerify || failed
                            ? scheme.error
                            : scheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                    ]),
                  ),
                ),
              ),
            ),
            MozeV070InlineBody(
              expanded: _expanded,
              onEscape: () => _islands.close(_islandId),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Divider(
                      height: 1,
                      color: scheme.outlineVariant.withValues(alpha: 0.55),
                    ),
                    const SizedBox(height: 7),
                    for (var i = 0; i < plan.steps.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 5),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 22,
                              child: Text(
                                '${i + 1}',
                                style: theme.textTheme.labelSmall,
                              ),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    plan.steps[i].title,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontWeight: plan.steps[i].id == step?.id
                                          ? FontWeight.w700
                                          : FontWeight.w400,
                                    ),
                                  ),
                                  Text(
                                    '${_deviceName(plan.steps[i].deviceId)} · ${mozeV070StepStatusLabel(context, plan.steps[i].status)}'
                                    '${plan.steps[i].error == null ? '' : ' · ${plan.steps[i].error}'}',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: plan.steps[i].error != null
                                          ? scheme.error
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (plan.steps[i].optional &&
                                plan.steps[i].status !=
                                    MozeDelegationStepStatus.done &&
                                plan.steps[i].status !=
                                    MozeDelegationStepStatus.skipped &&
                                plan.steps[i].status !=
                                    MozeDelegationStepStatus.cancelled)
                              TextButton(
                                key: ValueKey(
                                    'v070-delegation-island-skip-${plan.steps[i].id}'),
                                onPressed: _busyPlanId != null
                                    ? null
                                    : () => unawaited(_transition(
                                          plan,
                                          'skip',
                                          stepId: plan.steps[i].id,
                                        )),
                                child:
                                    Text(mozeV070Label(context, 'Skip', '跳过')),
                              ),
                          ],
                        ),
                      ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          _error!,
                          key: const ValueKey('v070-delegation-island-error'),
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.error),
                        ),
                      ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (!plan.steps.any((s) => s.id == 'select') &&
                            (plan.status == 'awaitingUser' ||
                                plan.steps.any((s) => s.needsReconfirm)))
                          FilledButton.tonalIcon(
                            key: const ValueKey(
                                'v070-delegation-island-review-confirm'),
                            onPressed: _open,
                            icon: const Icon(Icons.rule_rounded, size: 17),
                            label: Text(mozeV070Label(
                              context,
                              'Review and reconfirm',
                              '查看并重新确认',
                            )),
                          ),
                        FilledButton.tonalIcon(
                          key: const ValueKey('v070-delegation-island-open'),
                          onPressed: _open,
                          icon: const Icon(Icons.open_in_new_rounded, size: 17),
                          label: Text(mozeV070Label(
                              context, 'Open task details', '查看任务详情')),
                        ),
                        if (plan.selectedFileId != null &&
                            !_store
                                .casesFor(widget.workspaceScope)
                                .any((c) => c.id == 'case_file_${plan.id}'))
                          OutlinedButton.icon(
                            key: const ValueKey(
                                'v070-delegation-island-followup'),
                            onPressed: _busyPlanId != null
                                ? null
                                : () => unawaited(
                                      _controller
                                          .createArrivalFollowUp(
                                        widget.workspaceScope,
                                        plan.id,
                                      )
                                          .then((ok) {
                                        if (!mounted) return;
                                        setState(() {
                                          _error = ok
                                              ? null
                                              : mozeV070Label(
                                                  context,
                                                  'Could not create the arrival follow-up',
                                                  '无法创建到达跟进',
                                                );
                                        });
                                      }),
                                    ),
                            icon:
                                const Icon(Icons.fact_check_outlined, size: 17),
                            label: Text(mozeV070Label(
                              context,
                              'Follow up arrival',
                              '跟进文件到达',
                            )),
                          ),
                        if (done && resultLocation != null)
                          OutlinedButton.icon(
                            key:
                                const ValueKey('v070-delegation-island-result'),
                            onPressed: () => unawaited(_controller
                                .openReceivedFile(resultLocation)
                                .then((res) {
                              if (res['ok'] != true && mounted) {
                                setState(() => _error = mozeV070Label(context,
                                    'Could not open this result', '无法打开这个结果'));
                              }
                            })),
                            icon: const Icon(Icons.description_outlined,
                                size: 17),
                            label: Text(
                                mozeV070Label(context, 'Open result', '打开结果')),
                          ),
                        if (!done && needsVerify)
                          FilledButton.icon(
                            key:
                                const ValueKey('v070-delegation-island-verify'),
                            onPressed: _busyPlanId != null
                                ? null
                                : () => unawaited(_verify(plan)),
                            icon: const Icon(Icons.verified_outlined, size: 17),
                            label: Text(mozeV070Label(
                              context,
                              'Verify existing output',
                              '只读核对已有结果',
                            )),
                          ),
                        if (!done &&
                            !needsVerify &&
                            step?.status == MozeDelegationStepStatus.failed)
                          OutlinedButton(
                            key: const ValueKey('v070-delegation-island-retry'),
                            onPressed: _busyPlanId != null
                                ? null
                                : () => unawaited(_transition(
                                      plan,
                                      'retry',
                                      stepId: step?.id,
                                    )),
                            child: Text(
                                mozeV070Label(context, 'Retry step', '重试这一步')),
                          ),
                        if (!done && !needsVerify)
                          TextButton(
                            key: const ValueKey('v070-delegation-island-pause'),
                            onPressed: _busyPlanId != null
                                ? null
                                : () => unawaited(_transition(
                                      plan,
                                      plan.paused ? 'resume' : 'pause',
                                    )),
                            child: Text(mozeV070Label(
                              context,
                              plan.paused ? 'Resume' : 'Pause',
                              plan.paused ? '继续' : '暂停后续',
                            )),
                          ),
                        if (!done)
                          TextButton(
                            key:
                                const ValueKey('v070-delegation-island-cancel'),
                            onPressed: _busyPlanId != null
                                ? null
                                : () => unawaited(
                                      _transition(plan, 'cancel'),
                                    ),
                            child: Text(mozeV070Label(
                                context, 'Cancel remaining', '取消未执行步骤')),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

extension on Iterable<MozeDelegationPlan> {
  bool none(bool Function(MozeDelegationPlan) test) => !any(test);
}
