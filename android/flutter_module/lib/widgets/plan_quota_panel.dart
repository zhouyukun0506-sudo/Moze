import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../core/moze_diagnostics_log.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');

Map<String, Object?> _mapOf(Object? value) {
  if (value is! Map) return <String, Object?>{};
  return value.map((k, v) => MapEntry('$k', v));
}

List<Map<String, Object?>> _listOfMaps(Object? value) {
  if (value is! List) return const [];
  return value.map(_mapOf).where((m) => m.isNotEmpty).toList();
}

class PlanQuotaStore extends ChangeNotifier {
  PlanQuotaStore();

  static final PlanQuotaStore shared = PlanQuotaStore();

  Map<String, Object?>? report;
  bool loading = false;
  String? error;
  bool _hydrated = false;
  Future<Map<String, Object?>>? _inFlight;

  Future<void> hydrate() async {
    if (_hydrated) return;
    _hydrated = true;
    try {
      final cached = await _channel.invokeMapMethod<Object?, Object?>(
          'getWidgetState', {'key': 'moze_plan_quota_cache_v1'});
      if (report == null && cached?['report'] is Map) {
        report = _mapOf(cached!['report']);
        notifyListeners();
      }
    } catch (e, st) {
          mozeLog.warn('plan_quota_panel', 'caught exception in plan_quota_panel.notifyListeners', e, st);
        }
  }

  Future<Map<String, Object?>> refresh({bool force = false}) {
    final running = _inFlight;
    if (running != null) return running;
    loading = true;
    notifyListeners();
    final future = _fetch(force);
    _inFlight = future;
    return future.whenComplete(() {
      _inFlight = null;
      loading = false;
      notifyListeners();
    });
  }

  Future<Map<String, Object?>> _fetch(bool force) async {
    try {
      final data = await _channel.invokeMapMethod<Object?, Object?>(
          'getPlanUsage', {'refresh': force}).timeout(const Duration(seconds: 25));
      if (data == null) throw StateError('额度接口无响应');
      final map = _mapOf(data);
      report = map;
      error = null;
      notifyListeners();
      try {
        final statePayload = <String, Object?>{'report': map};
        await _channel.invokeMethod<void>('saveWidgetState', {
          'key': 'moze_plan_quota_cache_v1',
          'state': statePayload,
        });
      } catch (e, st) {
          mozeLog.warn('plan_quota_panel', 'caught exception in plan_quota_panel.notifyListeners', e, st);
        }
      return map;
    } catch (e) {
      error = '$e';
      notifyListeners();
      rethrow;
    }
  }
}

String? planUsageDriverHint(String serviceOrTitle) {
  final s = serviceOrTitle.toLowerCase();
  if (s.contains('chatgpt') || s.contains('codex')) return 'codex';
  if (s.contains('kimi') || s.contains('moonshot')) return 'kimi';
  if (s.contains('claude') || s.contains('anthropic')) return 'claude';
  if (s.contains('grok') || s.contains('xai') || s.contains('x.ai')) return 'grok';
  if (s.contains('antigravity') || s.contains('gemini')) return 'antigravity';
  if (s.contains('opencode')) return 'opencode';
  return null;
}

Map<String, Object?>? matchUsageProvider(
    Map<String, Object?> report, String serviceHint) {
  final providers = _listOfMaps(report['providers']);
  if (providers.isEmpty) return null;
  final driver = planUsageDriverHint(serviceHint);
  if (driver != null) {
    for (final p in providers) {
      if (p['driver'] == driver && p['ok'] == true) return p;
    }
    for (final p in providers) {
      if (p['driver'] == driver) return p;
    }
  }
  final needle = serviceHint.trim().toLowerCase();
  if (needle.length >= 3) {
    for (final p in providers) {
      final name = '${p['name'] ?? ''}'.toLowerCase();
      if (name.contains(needle) || needle.contains(name) && name.length >= 3) {
        return p;
      }
    }
  }
  return providers.length == 1 ? providers.first : null;
}

Map<String, Object?>? _meterFromWindow(String label, Map<String, Object?> win) {
  final available = win['available'] == true ||
      (win['available'] == null && win['usedPercent'] != null);
  if (!available) return null;
  final usedRaw = win['usedPercent'];
  final used = usedRaw is num ? usedRaw.toDouble().clamp(0, 100) : null;
  final meter = <String, Object?>{
    'label': label,
  };
  if (used != null) {
    meter['percent'] = used.round();
    meter['tone'] = used >= 95 ? 'danger' : (used >= 80 ? 'warn' : 'normal');
  } else {
    meter['usedText'] = '暂不可用';
  }
  final reset = '${win['resetsAt'] ?? ''}'.trim();
  if (reset.isNotEmpty) meter['resetsAt'] = reset;
  return meter;
}

Map<String, Object?> buildDirectUsageContent(
  Map<String, Object?> provider,
  Map<String, Object?> oldContent, {
  bool zh = true,
}) {
  final ok = provider['ok'] == true;
  final oldService = '${oldContent['service'] ?? ''}'.trim();
  final service = oldService.isNotEmpty
      ? oldService
      : ('${provider['name'] ?? '订阅额度'}'.trim().isEmpty
          ? 'Subscription'
          : '${provider['name']}'.trim());

  final meters = <Map<String, Object?>>[];
  final five = _meterFromWindow('5h', _mapOf(provider['fiveHour']));
  if (five != null) meters.add(five);
  final week = _meterFromWindow(zh ? '本周' : 'Weekly', _mapOf(provider['weekly']));
  if (week != null) meters.add(week);
  for (final extra in _listOfMaps(provider['extra'])) {
    final label = '${extra['label'] ?? 'Extra'}'.replaceAll('Monthly total', zh ? '月度总额' : 'Monthly total').replaceAll('Monthly code', zh ? '月度编程' : 'Monthly code');
    final m = _meterFromWindow(label, extra);
    if (m != null && meters.length < 10) meters.add(m);
  }

  final errorText = '${provider['error'] ?? ''}'.trim();
  final maxUsed = meters
      .map((m) => m['percent'] is num ? (m['percent'] as num).toDouble() : 0.0)
      .fold(0.0, (a, b) => a > b ? a : b);

  String status;
  if (!ok) {
    status = 'error';
  } else if (maxUsed >= 100) {
    status = 'limit';
  } else if (maxUsed >= 90) {
    status = 'warning';
  } else {
    status = 'ok';
  }

  if (meters.isEmpty) {
    meters.add({
      'label': ok ? (zh ? '当前套餐' : 'Plan') : (zh ? '状态' : 'Status'),
      'percent': 0,
      'usedText': ok ? (zh ? '未开放窗口' : 'Window unavailable') : (zh ? '读取失败' : 'Unavailable'),
    });
  }

  final content = <String, Object?>{
    'service': service,
    'status': status,
    'meters': meters,
    'updatedAt': DateTime.now().toUtc().toIso8601String(),
  };
  final badge = '${provider['plan'] ?? oldContent['badge'] ?? ''}'.trim();
  if (badge.isNotEmpty) content['badge'] = badge.length > 40 ? badge.substring(0, 40) : badge;
  final note = ok ? '' : (errorText.isNotEmpty ? errorText : (zh ? '额度读取失败' : 'Usage unavailable'));
  if (note.isNotEmpty) {
    content['note'] = note.length > 500 ? note.substring(0, 500) : note;
  }
  return content;
}

String _providerTitle(Map<String, Object?> p) {
  final driver = '${p['driver'] ?? ''}';
  if (driver == 'codex') return 'ChatGPT (Codex)';
  if (driver == 'kimi') return 'Kimi Code';
  if (driver == 'claude') return 'Claude';
  if (driver == 'grok') return 'Grok';
  return '${p['name'] ?? driver}';
}

class PlanQuotaPanel extends StatefulWidget {
  const PlanQuotaPanel({this.store, super.key});

  final PlanQuotaStore? store;

  @override
  State<PlanQuotaPanel> createState() => _PlanQuotaPanelState();
}

class _PlanQuotaPanelState extends State<PlanQuotaPanel> {
  PlanQuotaStore get _store => widget.store ?? PlanQuotaStore.shared;

  @override
  void initState() {
    super.initState();
    unawaited(_initStore());
  }

  Future<void> _initStore() async {
    await _store.hydrate();
    if (!mounted) return;
    try {
      await _store.refresh(force: false);
    } catch (e, st) {
          mozeLog.warn('plan_quota_panel', 'caught exception in plan_quota_panel.refresh', e, st);
        }
  }

  Future<void> _manualRefresh() async {
    try {
      await _store.refresh(force: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text('额度刷新失败：$e')));
    }
  }

  Widget _meterLine(BuildContext context, String label, Map<String, Object?> w) {
    final used = w['usedPercent'] is num ? (w['usedPercent'] as num).toDouble() : 0.0;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = used >= 95 ? scheme.error : (used >= 80 ? scheme.tertiary : scheme.primary);
    final reset = '${w['resetsAt'] ?? ''}'.trim();
    final dt = reset.isNotEmpty ? DateTime.tryParse(reset)?.toLocal() : null;
    final resetText = dt != null
        ? '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}'
        : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(label, style: theme.textTheme.bodySmall)),
          Text('已用 ${used.round()}%${resetText.isNotEmpty ? ' · $resetText 重置' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        ]),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: (used / 100).clamp(0.0, 1.0),
            minHeight: 6,
            valueColor: AlwaysStoppedAnimation<Color>(color),
            backgroundColor: scheme.surfaceContainerHighest,
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AnimatedBuilder(
      animation: _store,
      builder: (context, _) {
        final report = _store.report;
        final providers = report == null ? const <Map<String, Object?>>[] : _listOfMaps(report['providers']);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('AI 订阅额度', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                  Text('直连接口查询 · 不消耗模型额度', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ]),
              ),
              if (_store.loading)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else
                IconButton(
                  key: const ValueKey('plan-quota-refresh'),
                  tooltip: '立即从接口刷新额度',
                  onPressed: _manualRefresh,
                  icon: const Icon(Icons.refresh),
                ),
            ]),
            if (report == null && _store.loading) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
              const SizedBox(height: 12),
              Text('正在读取订阅额度…', style: theme.textTheme.bodySmall),
            ] else if (providers.isEmpty) ...[
              const SizedBox(height: 12),
              Text(_store.error != null ? '额度暂时不可用：${_store.error}' : '还没有读取到订阅账号额度，请先在引擎设置中登录 ChatGPT、Claude 或 Kimi Code。',
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
            ] else ...[
              for (final p in providers) ...[
                const SizedBox(height: 8),
                Row(children: [
                  Text(_providerTitle(p), style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                  if ('${p['plan'] ?? ''}'.trim().isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text('${p['plan']}', style: theme.textTheme.labelSmall),
                    ),
                  ],
                ]),
                const SizedBox(height: 8),
                if (p['ok'] != true)
                  Text('${p['error'] ?? '读取失败'}', style: theme.textTheme.bodySmall?.copyWith(color: scheme.error))
                else ...[
                  if (_mapOf(p['fiveHour'])['available'] == true)
                    _meterLine(context, '5 小时窗口', _mapOf(p['fiveHour'])),
                  if (_mapOf(p['weekly'])['available'] == true)
                    _meterLine(context, '每周窗口', _mapOf(p['weekly'])),
                  for (final extra in _listOfMaps(p['extra'])) ...[
                    if (extra['available'] != false && extra['usedPercent'] != null)
                      _meterLine(context, '${extra['label']}'.replaceAll('Monthly total', '月度总额').replaceAll('Monthly code', '月度编程'), extra),
                  ],
                ],
              ],
            ],
          ],
        );
      },
    );
  }
}
