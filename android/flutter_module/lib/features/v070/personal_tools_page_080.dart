import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/sha256_digest.dart';
import '../iui/iui_batch_action.dart';
import '../v060/context_folder.dart';
import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import 'personal_tools_080.dart';
import 'privacy_exclusions_080.dart';
import 'v070_assistant_center.dart';
import 'v070_ui_common.dart';
import '../../core/moze_bridge.dart';
import '../../core/moze_diagnostics_log.dart';

class MozePersonalToolsPage extends StatefulWidget {
  const MozePersonalToolsPage({
    required this.workspaceScope,
    this.initialTab = 0,
    super.key,
  });

  final String workspaceScope;
  final int initialTab;

  @override
  State<MozePersonalToolsPage> createState() => _MozePersonalToolsPageState();
}

class _MozePersonalToolsPageState extends State<MozePersonalToolsPage> {
  final _io = const ChannelIuiBatchHost();

  // Study tab state.
  final _studyTitle = TextEditingController();
  final _studyCause = TextEditingController();
  final _studyStepsRaw = TextEditingController();
  final _studyRangeStart = TextEditingController(text: '1');
  final _studyRangeEnd = TextEditingController(text: '1');
  List<MozeStudyReviewItem> _studyItems = [];
  String _studyStatus = '';

  // Trip tab state.
  final _people = TextEditingController(text: '2');
  final _budget = TextEditingController(text: '2000');
  final _transport = TextEditingController(text: '400');
  final _hotel = TextEditingController(text: '180');
  final _nights = TextEditingController(text: '3');
  final _food = TextEditingController(text: '80');
  final _activity = TextEditingController(text: '300');
  final _priceAgeDays = TextEditingController(text: '0');
  final _departDays = TextEditingController(text: '2');
  MozeTripResult? _tripResult;
  String _tripStatus = '';
  List<Map<String, Object?>> _tripChecklists = [];

  // Coordinator tab state.
  final _coordRequest = TextEditingController(text: '整理项目资料并生成一份摘要');
  final _coordObject = TextEditingController(text: '项目周报');
  final _participants = const [
    (id: 'researcher', title: '资料整理助理'),
    (id: 'analyst', title: '对照分析助理'),
    (id: 'writer', title: '撰稿执行助理'),
  ];
  String _writerRoleId = 'writer';
  List<MozeRolePlan>? _rolePlan;
  String _coordStatus = '';
  String _coordRunStatus = '';
  String? _activeRunId;
  MozeExecutorLeaseRegistry _leases = MozeExecutorLeaseRegistry();
  String _coordResultText = '';
  bool _coordBusy = false;

  // Workflow tab state.
  final _wfTitle = TextEditingController();
  final _wfTerms = TextEditingController();
  final _wfFormat =
      TextEditingController(text: '- {index}. {title}（来源：{source}）');
  final _wfFileName = TextEditingController(text: 'workflow-summary.md');
  List<MozeWorkflowTemplate> _templates = const [];
  String _wfStatus = '';

  static const _studyKey = 'mozeStudyNotebook080';
  static const _tripKey = 'mozeTripChecklists080';
  static const _leaseKey = 'mozeExecutorLeases080';
  static const _runKey = 'mozeCoordinationRuns080';
  static const _wfKey = 'mozeWorkflowTemplates080';

  @override
  void initState() {
    super.initState();
    unawaited(_loadAll());
  }

  @override
  void dispose() {
    _studyTitle.dispose();
    _studyCause.dispose();
    _studyStepsRaw.dispose();
    _studyRangeStart.dispose();
    _studyRangeEnd.dispose();
    _people.dispose();
    _budget.dispose();
    _transport.dispose();
    _hotel.dispose();
    _nights.dispose();
    _food.dispose();
    _activity.dispose();
    _priceAgeDays.dispose();
    _departDays.dispose();
    _coordRequest.dispose();
    _coordObject.dispose();
    _wfTitle.dispose();
    _wfTerms.dispose();
    _wfFormat.dispose();
    _wfFileName.dispose();
    super.dispose();
  }

  Future<Map<String, Object?>?> _readState(String key) {
    return _io.getWidgetState(key);
  }

  Future<void> _writeState(String key, Map<String, Object?> value) {
    return _io.saveWidgetState(key, value);
  }

  Future<void> _loadAll() async {
    try {
      final study = await _readState(_studyKey);
      final trips = await _readState(_tripKey);
      final lease = await _readState(_leaseKey);
      final wf = await _readState(_wfKey);
      if (!mounted) return;
      setState(() {
        _studyItems = [
          for (final e in (study?['items'] as List? ?? const []))
            if (MozeStudyReviewItem.fromJson(e) case final item?) item,
        ];
        _tripChecklists = [
          for (final e in (trips?['items'] as List? ?? const []))
            if (e is Map) Map<String, Object?>.from(e),
        ];
        if (lease != null) _leases.loadJson(lease);
        _templates = [
          for (final e in (wf?['items'] as List? ?? const []))
            if (MozeWorkflowTemplate.fromJson(e) case final t?) t,
        ];
      });
    } catch (e, st) {
          mozeLog.warn('personal_tools_page_080', 'caught exception in personal_tools_page_080.fromJson', e, st);
        }
  }

  List<Map<String, Object?>> _authorizedSources() {
    final rows = <Map<String, Object?>>[];
    for (final f
        in MozeContextFolderStore.shared.foldersFor(widget.workspaceScope)) {
      for (final i in f.items) {
        final excluded =
            MozePrivacyExclusions.shared.isExcludedFromModelContext({
          'threadId': i.source.threadId,
          'botId': i.source.botId,
          'path': i.source.docId,
        });
        if (excluded || i.accessState.name == 'revoked' || i.content.isEmpty)
          continue;
        rows.add({
          'title': i.title,
          'content': i.content,
          'source': i.fileName ?? i.source.threadId ?? f.name,
        });
      }
    }
    return rows;
  }

  Widget _sectionCard(String title, List<Widget> children) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                ...children,
              ],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      initialIndex: widget.initialTab.clamp(0, 3),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('学习与决策工具'),
          bottom: const TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(text: '复习错题'),
              Tab(text: '出行决策'),
              Tab(text: '协作分工'),
              Tab(text: '流程模板'),
            ],
          ),
        ),
        body: SafeArea(
          child: TabBarView(
            children: [
              _buildStudyTab(),
              _buildTripTab(),
              _buildCoordinatorTab(),
              _buildWorkflowTab(),
            ],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------- Study tab
  Widget _buildStudyTab() {
    final due = [..._studyItems]
      ..sort((a, b) => a.nextReviewAtMs.compareTo(b.nextReviewAtMs));
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        _sectionCard('新建错题 / 复习项', [
          TextField(
              controller: _studyTitle,
              decoration:
                  const InputDecoration(labelText: '题目或主题', isDense: true)),
          const SizedBox(height: 6),
          TextField(
              controller: _studyCause,
              decoration:
                  const InputDecoration(labelText: '错因分析', isDense: true)),
          const SizedBox(height: 6),
          TextField(
            controller: _studyStepsRaw,
            minLines: 3,
            maxLines: 6,
            decoration:
                const InputDecoration(labelText: '推导步骤（每行一步）', isDense: true),
          ),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
                child: TextField(
                    controller: _studyRangeStart,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: '选中起始步（从1起）', isDense: true))),
            const SizedBox(width: 8),
            Expanded(
                child: TextField(
                    controller: _studyRangeEnd,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: '选中结束步', isDense: true))),
          ]),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: _addStudyItem,
            child: const Text('保存错题并安排下次复习'),
          ),
          if (_studyStatus.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 6),
                child:
                    Text(_studyStatus, style: const TextStyle(fontSize: 12))),
        ]),
        _sectionCard('我的错题与复习（${due.length}）', [
          if (due.isEmpty) const Text('还没有错题记录。保存后会按间隔安排复习，并保留当前推导步骤。'),
          for (final item in due) _studyTile(item),
        ]),
      ],
    );
  }

  Widget _studyTile(MozeStudyReviewItem item) {
    final start = (int.tryParse(_studyRangeStart.text.trim()) ?? 1) - 1;
    final end = int.tryParse(_studyRangeEnd.text.trim()) ?? item.steps.length;
    final focusedSteps = mozeSelectedPartSteps(
      item.steps,
      startInclusive: start.clamp(0, item.steps.length),
      endExclusive: end.clamp(0, item.steps.length),
    );
    final nextText = DateTime.fromMillisecondsSinceEpoch(item.nextReviewAtMs)
        .toString()
        .substring(0, 16);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(
                child: Text(item.title,
                    style: const TextStyle(fontWeight: FontWeight.w600))),
            Text('阶段 ${item.stage} · 复习 ${item.reviewCount} 次',
                style: const TextStyle(fontSize: 11)),
          ]),
          Text('错因：${item.errorCause}', style: const TextStyle(fontSize: 12)),
          Text(
              '当前进度：第 ${item.steps.isEmpty ? 0 : (item.currentStepIndex + 1).clamp(1, item.steps.length)}/${item.steps.length} 步 · 下次复习：$nextText',
              style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 4),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title:
                const Text('查看推导与选中步段（只讲选中部分）', style: TextStyle(fontSize: 13)),
            subtitle: Text('当前选中范围显示 ${focusedSteps.length} 步',
                style: const TextStyle(fontSize: 11)),
            children: [
              for (var i = 0; i < focusedSteps.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('${i + 1}. ${focusedSteps[i]}',
                      style: const TextStyle(fontSize: 13)),
                ),
            ],
          ),
          Wrap(spacing: 6, children: [
            TextButton(
              onPressed: item.steps.isEmpty || item.currentStepIndex <= 0
                  ? null
                  : () => _updateStudyItem(item.copyWith(
                      currentStepIndex: item.currentStepIndex - 1)),
              child: const Text('上一步'),
            ),
            TextButton(
              onPressed: item.steps.isEmpty ||
                      item.currentStepIndex >= item.steps.length - 1
                  ? null
                  : () => _updateStudyItem(item.copyWith(
                      currentStepIndex: item.currentStepIndex + 1)),
              child: const Text('下一步'),
            ),
            FilledButton.tonal(
              onPressed: () => _reviewStudyGrade(item, MozeFsrsGrade.good),
              child: const Text('记住'),
            ),
            OutlinedButton(
              onPressed: () => _reviewStudyGrade(item, MozeFsrsGrade.again),
              child: const Text('重来'),
            ),
            OutlinedButton(
              onPressed: () => _reviewStudyGrade(item, MozeFsrsGrade.hard),
              child: const Text('困难'),
            ),
            OutlinedButton(
              onPressed: () => _reviewStudyGrade(item, MozeFsrsGrade.easy),
              child: const Text('轻松'),
            ),
          ]),
          const Divider(height: 16),
        ],
      ),
    );
  }

  Future<void> _addStudyItem() async {
    final steps = mozeParseStudySteps(_studyStepsRaw.text);
    if (_studyTitle.text.trim().isEmpty || steps.isEmpty) {
      setState(() => _studyStatus = '请填写题目并至少输入一行推导步骤');
      return;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final item = MozeStudyReviewItem(
      id: 'study_$nowMs',
      title: _studyTitle.text.trim(),
      steps: steps,
      errorCause: _studyCause.text.trim(),
      nextReviewAtMs: nowMs + 86400000,
      createdAtMs: nowMs,
    );
    final next = [..._studyItems, item];
    await _writeState(_studyKey, {
      'items': [for (final e in next) e.toJson()]
    });
    final back = await _readState(_studyKey);
    if (back?['items'] is List &&
        (back!['items'] as List).length == next.length) {
      setState(() {
        _studyItems = next;
        _studyStatus = '已保存并回读核实，首次复习安排在明天';
      });
    } else {
      setState(() => _studyStatus = '保存后回读不一致，未标记成功');
    }
  }

  Future<void> _reviewStudyGrade(MozeStudyReviewItem item, MozeFsrsGrade grade) {
    final updated = mozeScheduleFsrsReview(item,
        grade: grade, nowMs: DateTime.now().millisecondsSinceEpoch);
    return _updateStudyItem(updated);
  }

  Future<void> _updateStudyItem(MozeStudyReviewItem updated) async {
    final next = [
      for (final e in _studyItems)
        if (e.id == updated.id) updated else e
    ];
    await _writeState(_studyKey, {
      'items': [for (final e in next) e.toJson()]
    });
    if (mounted) setState(() => _studyItems = next);
  }

  // -------------------------------------------------------------- Trip tab
  MozeTripInput _readTripInput() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final ageDays = double.tryParse(_priceAgeDays.text.trim()) ?? 0;
    return MozeTripInput(
      people: int.tryParse(_people.text.trim()) ?? 2,
      budgetUsd: double.tryParse(_budget.text.trim()) ?? 2000,
      transportUnitUsd: double.tryParse(_transport.text.trim()) ?? 400,
      hotelPerNightUsd: double.tryParse(_hotel.text.trim()) ?? 180,
      nights: int.tryParse(_nights.text.trim()) ?? 3,
      foodPerDayPerPersonUsd: double.tryParse(_food.text.trim()) ?? 80,
      activityTotalUsd: double.tryParse(_activity.text.trim()) ?? 300,
      priceUpdatedAtMs: now - (ageDays * 86400000).round(),
    );
  }

  void _computeTrip([MozeTripInput? customInput]) {
    final input = customInput ?? _readTripInput();
    setState(() => _tripResult = computeMozeTripPlan(input));
  }

  Future<void> _saveTripChecklist() async {
    final result = _tripResult ?? computeMozeTripPlan(_readTripInput());
    final input = _readTripInput();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final departDays = int.tryParse(_departDays.text.trim()) ?? 2;
    final startMs = nowMs + departDays.clamp(1, 365) * 86400000;
    final items = <String>[
      '预算上限 \$${input.budgetUsd.toStringAsFixed(0)}（当前方案 \$${result.totalUsd.toStringAsFixed(0)}，余量 \$${result.remainingUsd.toStringAsFixed(0)}）',
      '交通 ${input.people} 人份 · 预计 \$${result.transportUsd.toStringAsFixed(0)}',
      '住宿 ${input.nights} 晚 · 餐费与活动预算已核对',
      '核对价格时效（当前 ${result.infoAgeDays.toStringAsFixed(1)} 天）与证件',
    ];
    final entry = {
      'id': 'trip_$nowMs',
      'savedAtMs': nowMs,
      'items': items,
      'input': input.toJson(),
    };
    final next = [..._tripChecklists, entry];
    await _writeState(_tripKey, {'items': next});
    // Create real local schedule event + reminder through existing store.
    final eventId = 'ev_trip_$nowMs';
    await MozeAssistant700Store.shared.upsertEvent(
      widget.workspaceScope,
      MozeScheduleEvent(
        id: eventId,
        workspace: widget.workspaceScope,
        title: '行前清单核对 · ${_people.text.trim()} 人出行',
        startAtMs: startMs,
        endAtMs: startMs + 3600000,
        reminders: [
          MozeScheduleReminder(
            id: 'rem_trip_$nowMs',
            atMs: startMs - 2 * 3600000,
            kind: 'prep',
            label: '查看行前预算与行李清单（共 ${items.length} 项）',
          ),
        ],
      ),
    );
    await MozeV070AssistantCenter.shared.syncReminders(widget.workspaceScope);
    final back = await _readState(_tripKey);
    if (!mounted) return;
    setState(() {
      if (back?['items'] is List) _tripChecklists = next;
      _tripStatus = '已保存行前清单并加入个人安排与本地提醒（事件 $eventId，提前 2 小时提醒）';
    });
  }

  Widget _buildTripTab() {
    final r = _tripResult;
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        _sectionCard('出行参数与预算余量', [
          Wrap(spacing: 8, runSpacing: 8, children: [
            _numBox(_people, '人数'),
            _numBox(_budget, '总预算 USD'),
            _numBox(_transport, '交通单价 USD'),
            _numBox(_hotel, '每晚住宿 USD'),
            _numBox(_nights, '晚数'),
            _numBox(_food, '每人每天餐费'),
            _numBox(_activity, '活动总开销'),
            _numBox(_priceAgeDays, '价格数据距今(天)'),
          ]),
          const SizedBox(height: 10),
          FilledButton.tonal(
              onPressed: () => _computeTrip(),
              child: const Text('重新计算开销与备选方案')),
          if (r != null) ...[
            const SizedBox(height: 10),
            Text(
                '交通 \$${r.transportUsd.toStringAsFixed(0)} · 住宿 \$${r.hotelUsd.toStringAsFixed(0)} · 餐费 \$${r.foodUsd.toStringAsFixed(0)} · 活动 \$${r.activityUsd.toStringAsFixed(0)}'),
            Text(
                '合计 \$${r.totalUsd.toStringAsFixed(0)} · 人均 \$${r.perPersonUsd.toStringAsFixed(0)} · ${r.remainingUsd >= 0 ? '余量' : '超支'} \$${r.remainingUsd.abs().toStringAsFixed(0)}',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            Text(
                '信息时效：${r.infoAgeDays.toStringAsFixed(1)} 天${r.isStaleInfo ? '（历史价格，可能已变化）' : ''}',
                style: const TextStyle(fontSize: 12)),
            for (final w in r.warnings)
              Text('提示：$w',
                  style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 8),
            const Text('备选方案（可直接采用并回填参数）：',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            for (final alt in r.alternatives)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(
                    '${alt.label}：新总价 \$${alt.totalUsd.toStringAsFixed(0)}（省 \$${alt.savingUsd.toStringAsFixed(0)}）'),
                trailing: TextButton(
                  onPressed: () {
                    final a = alt.adjustedInput;
                    setState(() {
                      _people.text = '${a.people}';
                      _transport.text = '${a.transportUnitUsd}';
                      _nights.text = '${a.nights}';
                    });
                    _computeTrip(a);
                  },
                  child: const Text('采用'),
                ),
              ),
          ],
          const Divider(height: 20),
          Row(children: [
            const Expanded(child: Text('出发天数（几天后出发）')),
            SizedBox(
                width: 60,
                child: TextField(
                    controller: _departDays,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(isDense: true))),
          ]),
          FilledButton.tonal(
            onPressed: _saveTripChecklist,
            child: const Text('保存行前清单并设置提醒'),
          ),
          if (_tripStatus.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_tripStatus, style: const TextStyle(fontSize: 12))),
          if (_tripChecklists.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('已保存行前清单 ${_tripChecklists.length} 份',
                  style: const TextStyle(fontSize: 12)),
            ),
        ]),
      ],
    );
  }

  Widget _numBox(TextEditingController c, String label) => SizedBox(
        width: 165,
        child: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: label, isDense: true),
        ),
      );

  // -------------------------------------------------------------- Coordinator tab
  Future<void> _previewRoles() async {
    setState(() {
      _rolePlan = mozePlanSingleWriterRoles(
        executorRoleId: _writerRoleId,
        participants: _participants,
        dataSources: const ['授权资料夹摘录', '项目已确认决定与未决事项'],
      );
      _coordStatus = '已生成单执行者分工预览：其余角色只能只读或提出建议。';
    });
  }

  Future<void> _startCoordination() async {
    if (_coordBusy) return;
    final objectId =
        _coordObject.text.trim().isEmpty ? '未命名对象' : _coordObject.text.trim();
    final runId = 'run_${DateTime.now().millisecondsSinceEpoch}';
    final freshLease = MozeExecutorLeaseRegistry();
    final savedLease = await _readState(_leaseKey);
    if (savedLease != null) freshLease.loadJson(savedLease);
    final conflict = freshLease.acquireLease(objectId, _writerRoleId, runId);
    if (conflict != null) {
      setState(() {
        _coordStatus = '启动被拒绝：$conflict';
        _coordRunStatus = '未启动（单执行者保护生效）';
      });
      return;
    }
    _leases = freshLease;
    await _writeState(_leaseKey, _leases.toJson());
    _activeRunId = runId;
    setState(() {
      _coordBusy = true;
      _coordRunStatus = '已锁定唯一执行者（$_writerRoleId），开始本地阶段 1/3：取资料…';
      _coordResultText = '';
    });
    final sources = _authorizedSources();
    final terms = _coordRequest.text
        .split(RegExp(r'[\s，,。？?]+'))
        .where((s) => s.length >= 2)
        .toList();
    final matched = sources
        .where((s) =>
            terms.isEmpty ||
            terms.any((t) => '${s['title']} ${s['content']}'.contains(t)))
        .toList();
    final buffer = StringBuffer();

    // Check stop/lease validity before optional native runtime dispatch.
    if (_leases.isRunStopped(runId) || !_leases.canDispatch(runId)) {
      await _finishStoppedRun(runId);
      return;
    }
    var serverCoordinated = false;
    var serverStatus = '';
    var effectiveRunId = runId;
    var remoteError = '';
    List<Object?> remoteSubtasks = const [];
    try {
      final remoteRes = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('runRuntimeCoordination', {
            'action': 'coordinate',
            'runId': runId,
            'objectId': objectId,
            'writerRoleId': _writerRoleId,
            'request': _coordRequest.text.trim(),
          })
          .timeout(const Duration(seconds: 6));
      if (!mounted) return;
      if (_leases.isRunStopped(runId)) {
        await _finishStoppedRun(runId);
        return;
      }
      if (remoteRes != null &&
          remoteRes['ok'] == true &&
          remoteRes['runId'] is String &&
          '${remoteRes['runId']}'.isNotEmpty) {
        serverCoordinated = true;
        effectiveRunId = '${remoteRes['runId']}';
        serverStatus = '${remoteRes['status'] ?? 'accepted'}';
        if (remoteRes['subtasks'] is List) {
          remoteSubtasks = List<Object?>.from(remoteRes['subtasks'] as List);
        }
        if (remoteRes['summary'] is String) {
          buffer
            ..clear()
            ..writeln('${remoteRes['summary']}');
        }
        // Poll coordinateStatus until the real backend lifecycle settles.
        for (var i = 0;
            i < 10 &&
                (serverStatus == 'accepted' || serverStatus == 'running') &&
                !_leases.isRunStopped(runId);
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          if (!mounted) return;
          final polled = await mozeFrontendChannel
              .invokeMapMethod<String, Object?>('runRuntimeCoordination', {
                'action': 'coordinateStatus',
                'runId': effectiveRunId,
              })
              .timeout(const Duration(seconds: 4));
          if (polled != null && polled['status'] is String) {
            serverStatus = '${polled['status']}';
            if (polled['subtasks'] is List) {
              remoteSubtasks = List<Object?>.from(polled['subtasks'] as List);
            }
            if (polled['summary'] is String) {
              buffer
                ..clear()
                ..writeln('${polled['summary']}');
            }
          } else {
            break;
          }
        }
      } else if (remoteRes != null && remoteRes['error'] is String) {
        remoteError = '${remoteRes['error']}';
      } else {
        remoteError = '协作服务未返回有效运行 ID';
      }
    } on MissingPluginException {
      remoteError = '当前环境未挂载宿主协作通道';
    } on PlatformException catch (e) {
      remoteError = e.message ?? e.code;
    } on TimeoutException {
      remoteError = '协作服务响应超时';
    }

    if (buffer.isEmpty) {
      final distinctSources =
          matched.map((m) => '${m['source']}').toSet().toList();
      buffer.writeln('## 目标：${_coordRequest.text.trim()}');
      buffer.writeln('目标对象：$objectId · 唯一执行者：$_writerRoleId（其他助理仅只读建议）');
      buffer.writeln(
          '已汇总 ${matched.length} 条授权资料，来自 ${distinctSources.length} 个不同来源。');
      for (final m in matched.take(6)) {
        buffer.writeln(
            '- ${m['title']}（${m['source']}）：${'${m['content']}'.replaceAll('\n', ' ').substring(0, ('${m['content']}').length.clamp(0, 80))}');
      }
      buffer.writeln(
          '分歧与版本提示：${distinctSources.length > 1 ? '存在多个不同来源，结论差异已并列保留，未自动合并覆盖。' : '来源单一，无跨来源分歧对比。'}');
      buffer.writeln('未完成项（需用户确认，未自动执行）：外发消息、修改远端文件、付费模型续写。');
    }

    _leases.releaseObject(objectId);
    await _writeState(_leaseKey, _leases.toJson());
    final resolvedStatus = serverCoordinated
        ? (serverStatus.isEmpty ? 'accepted' : serverStatus)
        : 'fallback_local_draft';
    final runRecord = {
      'id': effectiveRunId,
      'objectId': objectId,
      'writer': _writerRoleId,
      'status': resolvedStatus,
      if (remoteSubtasks.isNotEmpty) 'subtasks': remoteSubtasks,
      if (!serverCoordinated && remoteError.isNotEmpty) 'error': remoteError,
      'atMs': DateTime.now().millisecondsSinceEpoch,
      'result': buffer.toString(),
    };
    final prev = await _readState(_runKey);
    final list = [
      for (final e in (prev?['items'] as List? ?? const []))
        if (e is Map) Map<String, Object?>.from(e),
      runRecord,
    ];
    await _writeState(_runKey, {'items': list});
    if (!mounted) return;
    setState(() {
      _coordBusy = false;
      _activeRunId = null;
      _coordRunStatus = serverCoordinated
          ? '后端协作状态：$resolvedStatus（运行 ID：$effectiveRunId，${remoteSubtasks.length} 个子任务状态，未自动外发、未调用外部付费模型）'
          : '协作服务未启动（${remoteError.isEmpty ? '不可用' : remoteError}），仅保留本地草稿（未调用模型）';
      _coordResultText = buffer.toString();
    });
  }

  Future<void> _finishStoppedRun(String runId) async {
    _leases.stopRun(runId);
    try {
      await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('runRuntimeCoordination', {
            'action': 'coordinateCancel',
            'runId': runId,
          })
          .timeout(const Duration(seconds: 4));
    } on MissingPluginException {
      // Pure widget tests run without host channel.
    } on PlatformException {
      // Best-effort remote cancellation; local lease is still released below.
    } on TimeoutException {
      // Bounded cancellation.
    }
    await _writeState(_leaseKey, _leases.toJson());
    final prev = await _readState(_runKey);
    final list = [
      for (final e in (prev?['items'] as List? ?? const []))
        if (e is Map) Map<String, Object?>.from(e),
      {
        'id': runId,
        'objectId': _coordObject.text.trim(),
        'status': 'stopped',
        'atMs': DateTime.now().millisecondsSinceEpoch,
        'result': _coordResultText,
      },
    ];
    await _writeState(_runKey, {'items': list});
    if (!mounted) return;
    setState(() {
      _coordBusy = false;
      _activeRunId = null;
      _coordRunStatus = '已叫停并释放执行锁：后续阶段不再派发，已产出部分保留。';
    });
  }

  Widget _buildCoordinatorTab() {
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        _sectionCard('主助理协调分工（同一目标只允许一个执行者）', [
          TextField(
              controller: _coordRequest,
              decoration:
                  const InputDecoration(labelText: '这次要完成什么', isDense: true)),
          const SizedBox(height: 6),
          TextField(
              controller: _coordObject,
              decoration: const InputDecoration(
                  labelText: '目标对象（锁定写入权）', isDense: true)),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: _writerRoleId,
            decoration:
                const InputDecoration(labelText: '指定唯一执行者', isDense: true),
            items: [
              for (final p in _participants)
                DropdownMenuItem(value: p.id, child: Text(p.title)),
            ],
            onChanged: (v) => setState(() => _writerRoleId = v ?? 'writer'),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            OutlinedButton(
                onPressed: _previewRoles, child: const Text('生成分工预览')),
            FilledButton.tonal(
              onPressed: _coordBusy ? null : _startCoordination,
              child: const Text('确认启动本地分工执行'),
            ),
            if (_coordBusy || _activeRunId != null)
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                    backgroundColor:
                        Theme.of(context).colorScheme.errorContainer),
                onPressed: _activeRunId == null
                    ? null
                    : () => _finishStoppedRun(_activeRunId!),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('中途叫停'),
              ),
          ]),
          if (_coordStatus.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 6),
                child:
                    Text(_coordStatus, style: const TextStyle(fontSize: 12))),
          if (_coordRunStatus.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(_coordRunStatus,
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w600))),
          if (_rolePlan != null) ...[
            const SizedBox(height: 8),
            for (final r in _rolePlan!)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                    '${r.title} · ${r.mode} · 数据：${r.usesData.join('、')}',
                    style: const TextStyle(fontSize: 12)),
              ),
            const Text('需确认动作：任何外发或远端写入；当前预览与本地汇总均不自动外发。',
                style: TextStyle(fontSize: 12)),
          ],
        ]),
        if (_coordResultText.isNotEmpty)
          _sectionCard('最终汇总结果（含来源与未完成项）', [
            SelectableText(_coordResultText,
                style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: () => _copyToClipboard(_coordResultText, '已复制协作结果'),
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('复制结果'),
            ),
          ]),
      ],
    );
  }

  Future<void> _copyToClipboard(String text, String notice) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) mozeV070Report(context, notice);
  }

  // -------------------------------------------------------------- Workflow tab
  Future<void> _saveTemplate() async {
    final title = _wfTitle.text.trim();
    if (title.isEmpty) {
      setState(() => _wfStatus = '请填写模板名称');
      return;
    }
    final rawFile = _wfFileName.text.trim().isEmpty
        ? 'workflow-summary.md'
        : _wfFileName.text.trim();
    final cleanFile = rawFile.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final cleanFormat = scrubMozeWorkflowParam(_wfFormat.text.trim().isEmpty
        ? '- {index}. {title}（来源：{source}）'
        : _wfFormat.text.trim());
    final terms = [
      for (final t in _wfTerms.text.split(RegExp(r'[,，\s]+')))
        if (scrubMozeWorkflowParam(t).trim().isNotEmpty)
          scrubMozeWorkflowParam(t),
    ];
    final t = MozeWorkflowTemplate(
      id: 'wf_${DateTime.now().millisecondsSinceEpoch}',
      title: scrubMozeWorkflowParam(title),
      filterTerms: terms,
      formatLine: cleanFormat,
      fileName: cleanFile,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    final next = [..._templates, t];
    await _writeState(_wfKey, {
      'items': [for (final e in next) e.toJson()]
    });
    final back = await _readState(_wfKey);
    if (!mounted) return;
    if (back?['items'] is List) {
      setState(() {
        _templates = next;
        _wfStatus = '模板已保存并回读核实（不含密钥、私人绝对路径或上次授权）';
      });
    } else {
      setState(() => _wfStatus = '模板回读不一致，未标记保存成功');
    }
  }

  Future<void> _runWorkflowTemplate(MozeWorkflowTemplate t,
      {required bool exportFile}) async {
    final all = _authorizedSources();
    final selected = selectMozeWorkflowSources(t, all);
    final md = renderMozeWorkflowMarkdown(t, selected,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (!exportFile) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: SingleChildScrollView(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('试跑预览 · ${t.title}',
                        style: Theme.of(sheet).textTheme.titleMedium),
                    const Text('步骤：取资料 → 对照筛选 → 整理渲染（未写文件）',
                        style: TextStyle(fontSize: 12)),
                    const SizedBox(height: 10),
                    SelectableText(md.isEmpty ? '未匹配到授权资料' : md),
                  ]),
            ),
          ),
        ),
      );
      return;
    }
    final env = await IuiBatchEnvironment.load(_io);
    if (!env.supported || env.workspaceRoot == null || !mounted) {
      setState(() => _wfStatus = '当前不是可写的本机工作区（可能为远端/只读/旧端），未导出任何文件');
      return;
    }
    final digest = sha256HexOfString(md);
    final actionId = 'wf${digest.substring(0, 24)}';
    final rec = await _io.createWorkspaceFileText({
      'workspaceRoot': env.workspaceRoot,
      'directory': env.workspaceRoot,
      'fileName': t.safeFileName(),
      'text': md,
      'actionId': actionId,
    });
    final path = rec['path'] as String?;
    if (path == null || rec['sha256'] != digest) {
      setState(() => _wfStatus = '交付文件回执校验未通过，未标记完成');
      return;
    }
    final back = await _io
        .readFilePreview({'path': path, 'workspaceRoot': env.workspaceRoot});
    if (back == md) {
      setState(() => _wfStatus = '模板执行完成并已回读核实：$path（${selected.length} 条来源）');
    } else {
      setState(() => _wfStatus = '导出后文件内容回读不一致，未标记成功');
    }
  }

  Widget _buildWorkflowTab() {
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        _sectionCard('保存可复用流程模板', [
          Text('只保存步骤与参数；自动清除密钥样式、绝对私人路径与鉴权参数。',
              style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 8),
          TextField(
              controller: _wfTitle,
              decoration:
                  const InputDecoration(labelText: '模板名称', isDense: true)),
          const SizedBox(height: 6),
          TextField(
              controller: _wfTerms,
              decoration: const InputDecoration(
                  labelText: '取资料关键词（逗号分隔，留空取全部）', isDense: true)),
          const SizedBox(height: 6),
          TextField(
              controller: _wfFormat,
              decoration: const InputDecoration(
                  labelText: '整理格式行（{index} {title} {source} {content}）',
                  isDense: true)),
          const SizedBox(height: 6),
          TextField(
              controller: _wfFileName,
              decoration: const InputDecoration(
                  labelText: '交付文件名（.md）', isDense: true)),
          const SizedBox(height: 8),
          FilledButton.tonal(
              onPressed: _saveTemplate, child: const Text('保存流程模板')),
          if (_wfStatus.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_wfStatus, style: const TextStyle(fontSize: 12))),
        ]),
        _sectionCard('已保存模板（${_templates.length}）', [
          if (_templates.isEmpty)
            const Text('还没有流程模板。保存后可随时审阅、试跑预览或确认导出到本机工作区。'),
          for (final t in _templates)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.title,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text(
                        '筛选：${t.filterTerms.join(' / ')} · 文件：${t.safeFileName()}',
                        style: const TextStyle(fontSize: 12)),
                    Wrap(spacing: 6, children: [
                      TextButton(
                          onPressed: () => _showTemplateParams(t),
                          child: const Text('审阅步骤参数')),
                      OutlinedButton(
                          onPressed: () =>
                              _runWorkflowTemplate(t, exportFile: false),
                          child: const Text('试跑预览')),
                      FilledButton.tonal(
                          onPressed: () => _confirmExportTemplate(t),
                          child: const Text('确认生成并导出')),
                    ]),
                    const Divider(height: 12),
                  ]),
            ),
        ]),
      ],
    );
  }

  Future<void> _showTemplateParams(MozeWorkflowTemplate t) async {
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('模板审阅 · ${t.title}'),
        content: Text(
            '步骤顺序：\n1. 取资料：只读当前工作区已授权、未撤权的资料夹条目\n2. 对照筛选：关键词 ${t.filterTerms.join(', ')}\n3. 整理：格式行 ${t.formatLine}\n4. 交付：在本机工作区根目录另存 ${t.safeFileName()}（不覆盖已有同名文件）\n\n固化内容：无密钥、无私人绝对路径、无上次授权。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d), child: const Text('知道了'))
        ],
      ),
    );
  }

  Future<void> _confirmExportTemplate(MozeWorkflowTemplate t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('确认运行「${t.title}」？'),
        content: Text(
            '将从当前授权资料取数并整理生成 ${t.safeFileName()} 到本机工作区（自动避免同名覆盖，生成后回读核对）。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('确认执行')),
        ],
      ),
    );
    if (ok == true && mounted) await _runWorkflowTemplate(t, exportFile: true);
  }
}
