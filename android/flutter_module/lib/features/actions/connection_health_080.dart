import 'dart:convert';

import 'package:flutter/services.dart';

import '../../core/moze_bridge.dart';

class MozeConnectionHealthEntry {
  const MozeConnectionHealthEntry({
    required this.service,
    required this.accountScope,
    required this.authState,
    required this.lastSuccessAtMs,
    required this.readOnlyCheckedAtMs,
    required this.canDo,
    required this.fixEntry,
    required this.detail,
  });

  final String service;
  final String accountScope;
  final String authState; // authorized | signed-out | denied | unavailable | needs-setup
  final int? lastSuccessAtMs;
  final int readOnlyCheckedAtMs;
  final List<String> canDo;
  final String fixEntry;
  final String detail;

  Map<String, Object?> toJson() => {
        'service': service,
        'accountScope': accountScope,
        'authState': authState,
        if (lastSuccessAtMs != null) 'lastSuccessAtMs': lastSuccessAtMs,
        'readOnlyCheckedAtMs': readOnlyCheckedAtMs,
        'canDo': canDo,
        'fixEntry': fixEntry,
        'detail': detail,
      };
}

/// Interface exposes ONLY read operations — no send-test-email or model calls
/// are representable here.
abstract interface class MozeConnectionReadProbe {
  Future<Map<String, Object?>> readStatus(String service);
}

class ChannelMozeConnectionReadProbe implements MozeConnectionReadProbe {
  const ChannelMozeConnectionReadProbe();

  @override
  Future<Map<String, Object?>> readStatus(String service) async {
    final op = service == 'email' ? 'email' : 'service';
    final args = service == 'email' ? '{}' : jsonEncode({'service': service});
    final raw = await mozeFrontendChannel.invokeMethod<String>(
        'connectedAppsAction', {'operation': op, 'arguments': args});
    final decoded = jsonDecode(raw ?? '{}');
    if (decoded is! Map) return {'ok': false, 'code': 'invalid'};
    if (decoded['ok'] != true) {
      return {'ok': false, 'code': '${decoded['code'] ?? 'failed'}'};
    }
    return {'ok': true, 'data': decoded['data']};
  }
}

Future<MozeConnectionHealthEntry> runMozeReadOnlyConnectionCheck(
  String service, {
  MozeConnectionReadProbe probe = const ChannelMozeConnectionReadProbe(),
  int? nowMs,
}) async {
  final checkedAt = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  Map<String, Object?> res;
  try {
    res = await probe.readStatus(service).timeout(const Duration(seconds: 12));
  } on PlatformException catch (e) {
    res = {'ok': false, 'code': e.code};
  } catch (_) {
    res = {'ok': false, 'code': 'unavailable'};
  }

  final code = '${res['code'] ?? ''}';
  final ok = res['ok'] == true;
  final data = res['data'] is Map ? Map<String, Object?>.from(res['data'] as Map) : const <String, Object?>{};

  if (!ok) {
    return MozeConnectionHealthEntry(
      service: service,
      accountScope: '未读取（$code）',
      authState: code == 'denied' || code == '403' ? 'denied' : 'unavailable',
      lastSuccessAtMs: null,
      readOnlyCheckedAtMs: checkedAt,
      canDo: const [],
      fixEntry: 'settings/connected-apps/$service',
      detail: code == 'denied' ? '需要所有者权限或未授权' : '只读状态检查未成功，未发送任何测试请求',
    );
  }

  if (service == 'email') {
    final state = '${data['state'] ?? ''}';
    final accounts = [
      for (final a in (data['accounts'] as List? ?? const []))
        if (a is Map) a,
    ];
    if (accounts.isEmpty) {
      return MozeConnectionHealthEntry(
        service: service,
        accountScope: '无已配置邮箱账户',
        authState: state == 'unavailable' ? 'unavailable' : 'signed-out',
        lastSuccessAtMs: null,
        readOnlyCheckedAtMs: checkedAt,
        canDo: const [],
        fixEntry: 'settings/email/add',
        detail: '在设置中添加邮箱账户后可在此查看范围',
      );
    }
    final canDo = <String>{};
    for (final a in accounts) {
      if (a['imapHost'] is String && (a['imapHost'] as String).isNotEmpty) canDo.add('读取授权邮箱邮件');
      if (a['smtpHost'] is String && (a['smtpHost'] as String).isNotEmpty) canDo.add('经确认后发送邮件');
    }
    final sendProblems = [
      for (final a in accounts)
        if ('${a['sendingProblem'] ?? ''}'.isNotEmpty) '${a['sendingProblem']}',
    ];
    return MozeConnectionHealthEntry(
      service: service,
      accountScope: [for (final a in accounts) '${a['address'] ?? ''}'].join(', '),
      authState: 'authorized',
      lastSuccessAtMs: checkedAt,
      readOnlyCheckedAtMs: checkedAt,
      canDo: canDo.toList(),
      fixEntry: 'settings/connected-apps/email',
      detail: sendProblems.isNotEmpty ? '部分账户发信受限：${sendProblems.first}' : 'IMAP/SMTP 状态已只读核实（未发测试邮件）',
    );
  }

  final rows = <Map<Object?, Object?>>[];
  var serviceConnected = false;
  if (data['accounts'] is List) {
    for (final row in (data['accounts'] as List)) {
      if (row is Map) rows.add(row);
    }
  } else if (data['services'] is Map) {
    final servicesMap = data['services'] as Map;
    final entry = servicesMap[service] ??
        (servicesMap.length == 1 ? servicesMap.values.first : null);
    if (entry is Map) {
      final status = '${entry['status'] ?? ''}'.toUpperCase();
      serviceConnected = entry['connected'] == true || status == 'ACTIVE';
      final nested = entry['accounts'];
      if (nested is List) {
        for (final row in nested) {
          if (row is Map) rows.add(row);
        }
      }
    }
  } else if (data['services'] is List) {
    for (final row in (data['services'] as List)) {
      if (row is Map) rows.add(row);
    }
  }
  final authorized = rows.isNotEmpty || serviceConnected || data['connected'] == true;
  final labels = [
    for (final r in rows)
      '${r['alias'] ?? r['email'] ?? r['name'] ?? r['id'] ?? ''}'.trim(),
  ].where((s) => s.isNotEmpty).toList(growable: false);
  final scopeLabel = !authorized
      ? '已读取服务状态（0 个连接账号）'
      : (labels.isNotEmpty
          ? '${rows.length} 个已连接账号（${labels.join('、')}）'
          : (rows.isNotEmpty ? '${rows.length} 个连接账号范围已读取' : '服务已连接（活跃状态）'));
  return MozeConnectionHealthEntry(
    service: service,
    accountScope: scopeLabel,
    authState: authorized ? 'authorized' : 'signed-out',
    lastSuccessAtMs: authorized ? checkedAt : null,
    readOnlyCheckedAtMs: checkedAt,
    canDo: authorized ? const ['读取服务内授权工具清单'] : const [],
    fixEntry: 'settings/connected-apps/$service',
    detail: '只读自检完成，未消耗模型额度或发送测试消息',
  );
}
