part of 'productivity_501.dart';

final _device501 = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');
final _ticket501 = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
final _unsafe501 = RegExp(r'[\p{Cc}\p{Cf}\p{Cs}\p{Zl}\p{Zp}]', unicode: true);

enum MozeSearchIssueKind {
  permissionRevoked,
  messageDeleted,
  partialSource,
  invalidQuery,
  staleWorkspace,
  sourceUnavailable,
  hostUnsupported,
  resultUnavailable,
}

class MozeSearchIssue {
  const MozeSearchIssue(this.kind, {this.sources = const [], this.detail});
  final MozeSearchIssueKind kind;
  final List<String> sources;
  final String? detail;
}

class MozeSearchSourceFailure {
  const MozeSearchSourceFailure(this.source, {this.permissionDenied = false});
  final String source;
  final bool permissionDenied;
}

bool _searchPermissionError(Object error) {
  final raw = error is PlatformException
      ? '${error.code} ${error.message ?? ''}'
      : error is FormatException
          ? error.message
          : '$error';
  final code = raw.toLowerCase();
  return code.contains('permission') ||
      code.contains('revoked') ||
      code.contains('forbidden') ||
      code.contains('unauthorized') ||
      code.contains('grant') ||
      code.contains('denied') ||
      code.contains('401') ||
      code.contains('403');
}

String mozeSearchIssueText(MozeSearchIssue issue, {required bool chinese}) {
  switch (issue.kind) {
    case MozeSearchIssueKind.permissionRevoked:
      return chinese
          ? '权限已撤回，请刷新工作区或重新授权。'
          : 'Access was revoked. Refresh the workspace or grant permission again.';
    case MozeSearchIssueKind.messageDeleted:
      return chinese
          ? '这条消息已不在会话中。'
          : 'This message is no longer in the conversation.';
    case MozeSearchIssueKind.partialSource:
      final names = issue.sources.isEmpty
          ? (chinese ? '部分来源' : 'some sources')
          : issue.sources.join(' · ');
      return chinese
          ? '部分来源暂不可用：$names，已显示其余结果。'
          : 'Some sources could not be searched: $names. Other results are shown.';
    case MozeSearchIssueKind.invalidQuery:
      return chinese ? '关键词最长 256 个字符。' : 'Use up to 256 characters.';
    case MozeSearchIssueKind.staleWorkspace:
      return chinese
          ? '请在当前工作区重新打开搜索。'
          : 'Reopen search in this workspace.';
    case MozeSearchIssueKind.sourceUnavailable:
      return chinese
          ? '来源暂时无法搜索，请重试。'
          : 'The source could not be searched. Try again.';
    case MozeSearchIssueKind.hostUnsupported:
      return chinese
          ? '当前设备无法加载更早的历史消息。'
          : 'This device cannot load older history for that message.';
    case MozeSearchIssueKind.resultUnavailable:
      return chinese
          ? '结果已不可用，请重新搜索。'
          : 'Result unavailable. Refresh the search.';
  }
}

MozeSearchIssue mozeSearchIssueFromError(Object error) {
  if (error is MissingPluginException) {
    return const MozeSearchIssue(MozeSearchIssueKind.hostUnsupported);
  }
  if (error is TimeoutException) {
    return const MozeSearchIssue(MozeSearchIssueKind.sourceUnavailable);
  }
  if (error is FormatException) {
    final code = error.message.toLowerCase();
    if (code == 'message_deleted' ||
        code == 'stale_file' ||
        code == 'not_found' ||
        code == 'no_such_message') {
      return const MozeSearchIssue(MozeSearchIssueKind.messageDeleted);
    }
    if (code == 'grant' ||
        code == 'expired' ||
        code == 'denied' ||
        code == 'permission' ||
        code == 'permission_revoked') {
      return const MozeSearchIssue(MozeSearchIssueKind.permissionRevoked);
    }
    if (code == 'query') {
      return const MozeSearchIssue(MozeSearchIssueKind.invalidQuery);
    }
    if (code == 'stale' || code == 'workspace') {
      return const MozeSearchIssue(MozeSearchIssueKind.staleWorkspace);
    }
    return const MozeSearchIssue(MozeSearchIssueKind.sourceUnavailable);
  }
  if (error is PlatformException) {
    final code = error.code.toLowerCase();
    final text = '$code ${error.message ?? ''}'.toLowerCase();
    if (text.contains('message_not_found') ||
        text.contains('no_such_message') ||
        text.contains('message_deleted') ||
        text.contains('stale_file') ||
        text.contains('no such message')) {
      return const MozeSearchIssue(MozeSearchIssueKind.messageDeleted);
    }
    if (text.contains('permission') ||
        text.contains('revoked') ||
        text.contains('forbidden') ||
        text.contains('unauthorized') ||
        text.contains('grant') ||
        code == '401' ||
        code == '403') {
      return const MozeSearchIssue(MozeSearchIssueKind.permissionRevoked);
    }
    if (text.contains('not_implemented') ||
        text.contains('unimplemented') ||
        text.contains('unsupported') ||
        text.contains('missingplugin')) {
      return const MozeSearchIssue(MozeSearchIssueKind.hostUnsupported);
    }
    return const MozeSearchIssue(MozeSearchIssueKind.sourceUnavailable);
  }
  return const MozeSearchIssue(MozeSearchIssueKind.sourceUnavailable);
}

class MozeLocalQuery {
  const MozeLocalQuery(this.hits, this.unavailable, this.limited,
      {this.failures = const []});
  final List<MozeDataRow> hits;
  final List<String> unavailable;
  final bool limited;
  final List<MozeSearchSourceFailure> failures;

  bool get permissionRevoked =>
      failures.any((failure) => failure.permissionDenied);
  MozeSearchIssue? get partialIssue => failures.isEmpty
      ? null
      : MozeSearchIssue(MozeSearchIssueKind.partialSource,
          sources: unavailable);
}

/// Never background-query an unselected phone. The caller explicitly requests
/// one bounded projection. The phone is authoritative; all reads fail closed
/// on grant expiry, downgrade, pairing change or a hidden/abandoned screen.
class MozePhoneQuery {
  MozePhoneQuery(
      {required this.id, required this.grant, required this.current, this.label});
  final String id, grant;
  final String? label;
  final bool Function() current;
  final _clock = Stopwatch()..start();
  static const _limit = Duration(seconds: 5);
  int _until = 0;

  bool get live =>
      current() &&
      _clock.elapsed.inSeconds < 90 &&
      _until > DateTime.now().millisecondsSinceEpoch;

  void _check() {
    if (!current() || _clock.elapsed.inSeconds >= 90) {
      throw const FormatException('expired');
    }
  }

  Future<void> verify() async {
    _check();
    if (!_device501.hasMatch(id) || !_ticket501.hasMatch(grant)) {
      throw const FormatException('identity');
    }
    final lease = await _frontend501.invokeMapMethod<String, Object?>(
        'getPhoneRelayState', {'id': id}).timeout(_limit);
    _check();
    final scopes = lease?['scopes'];
    final until = lease?['expiresAt'];
    if (lease == null ||
        lease['v'] is! int ||
        lease['v'] != 1 ||
        lease['deviceId'] != id ||
        lease['grantId'] != grant ||
        lease['connected'] != true ||
        lease['delegated'] != true ||
        scopes is! List ||
        !scopes.every((v) => v is String) ||
        !const ['chat', 'files', 'tasks'].every(scopes.contains) ||
        until is! int ||
        until <= DateTime.now().millisecondsSinceEpoch) {
      _until = 0;
      throw const FormatException('grant');
    }
    _until = until;
  }

  Future<List<MozeDataRow>> find(String query) async {
    if (query.isEmpty ||
        query.trim() != query ||
        query.length > 120 ||
        _unsafe501.hasMatch(query)) {
      throw const FormatException('query');
    }
    await verify();
    if (!live) throw const FormatException('expired');
    final acknowledgement = await _frontend501
        .invokeMapMethod<String, Object?>('requestPhoneRelay', {
      'id': id,
      'grantId': grant,
      'kind': 'search.read',
      'body': {'query': query}
    }).timeout(_limit);
    final ticket = acknowledgement?['id'];
    if (!live ||
        acknowledgement == null ||
        acknowledgement.length != 2 ||
        acknowledgement['v'] is! int ||
        acknowledgement['v'] != 1 ||
        ticket is! String ||
        !_ticket501.hasMatch(ticket)) {
      throw const FormatException('ticket');
    }
    while (live) {
      final answer = await _frontend501.invokeMapMethod<String, Object?>(
          'readPhoneRelay', {'id': id, 'requestId': ticket}).timeout(_limit);
      if (!live ||
          answer == null ||
          answer.length != 3 ||
          answer['v'] is! int ||
          answer['v'] != 1 ||
          answer['body'] is! Map) {
        throw const FormatException('reply');
      }
      if (answer['status'] == 'pending') {
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        continue;
      }
      if (answer['status'] != 'ok') throw const FormatException('denied');
      final body = answer['body'] as Map;
      final rows = body['items'];
      if (body.length != 1 || rows is! List || rows.length > 40) {
        throw const FormatException('schema');
      }
      final result = <MozeDataRow>[];
      const fields = {
        'kind',
        'title',
        'snippet',
        'botId',
        'threadId',
        'messageId'
      };
      for (final item in rows) {
        if (item is! Map ||
            item.length != fields.length ||
            !fields.every((key) => item[key] is String)) {
          throw const FormatException('row');
        }
        final heading = item['title'] as String;
        final preview = item['snippet'] as String;
        final kind = item['kind'] as String;
        final ids =
            [item['botId'], item['threadId'], item['messageId']].cast<String>();
        if (heading.trim().isEmpty ||
            heading.length > 120 ||
            preview.length > 240 ||
            _unsafe501.hasMatch(heading + preview) ||
            !{'file', 'message', 'task'}.contains(kind) ||
            (kind == 'message'
                ? !ids.every(_device501.hasMatch)
                : ids.any((v) => v.isNotEmpty)) ||
            (kind == 'file' &&
                (heading.contains('/') ||
                    heading.contains('\\') ||
                    heading.startsWith('.')))) {
          throw const FormatException('invalid_row');
        }
        final label = _display501(this.label);
        result.add({
          ...MozeDataRow.from(item),
          'deviceId': id,
          'grantId': grant,
          'source': 'phone:$id',
          'sourceKind': 'phone',
          'sourceDeviceId': id,
          'sourceDeviceLabel': label.isEmpty ? _display501(id) : label,
          'workspaceScope': 'phone:$id',
          'workspaceLabel': label.isEmpty ? _display501(id) : label,
        });
      }
      await verify();
      return List.unmodifiable(result);
    }
    throw const FormatException('expired');
  }
}

String _display501(Object? raw) =>
    raw is String ? raw.replaceAll(_unsafe501, ' ').trim() : '';

/// Keep each successful source when another one is unavailable. Only show an
/// empty state after all the requested sources have completed normally.
Future<MozeLocalQuery> mozeSearchWorkspace(
    String query, WorkspaceTicket ticket, bool Function() current,
    {MozeSearchQueryFilter filter = const MozeSearchQueryFilter(),
    List<String>? candidateKeywords}) async {
  await MozePrivacyExclusions.shared.ensureLoaded();
  final key = query.toLowerCase().trim();
  final unavailable = <String>[];
  final failures = <MozeSearchSourceFailure>[];
  var limited = false;
  const wait = Duration(seconds: 12);
  if (key.isEmpty || key.length > 256 || !current() || !ticket.isCurrent) {
    throw const FormatException('query');
  }
  bool active() => current() && ticket.isCurrent;
  final matchKeys = (candidateKeywords == null || candidateKeywords.isEmpty)
      ? [key]
      : [for (final k in candidateKeywords) if (k.trim().isNotEmpty) k.toLowerCase().trim()];
  bool hit(Object? label) {
    final text = _display501(label).toLowerCase();
    return matchKeys.any((k) => k.isNotEmpty && text.contains(k));
  }
  Future<List<MozeDataRow>> run(
      String kind, Future<List<MozeDataRow>> Function() load) async {
    if (!active()) return [];
    try {
      final found = await load();
      final label = _display501(ticket.label);
      final meta = <String, Object?>{
        'source': ticket.scope,
        'workspaceScope': ticket.scope,
        'workspaceLabel': label,
        'sourceKind': ticket.isLocal ? 'local' : 'mac',
        'sourceDeviceId': ticket.computerId ?? 'local',
        'sourceDeviceLabel': label,
        'kind': kind,
      };
      return [
        for (final row in found) {...row, ...meta}
      ];
    } catch (error) {
      unavailable.add(kind);
      failures.add(MozeSearchSourceFailure(kind,
          permissionDenied: _searchPermissionError(error)));
      return [];
    }
  }

  final groups = await Future.wait([
    run('message', () async {
      final rows = await _frontend501.invokeListMethod<Object?>(
          'searchMessages', {
            'query': (candidateKeywords != null && candidateKeywords.isNotEmpty)
                ? candidateKeywords.first
                : query,
          }).timeout(wait);
      if (rows == null) throw const FormatException('messages');
      limited |= rows.length >= 20;
      return [
        for (final row in _records501(rows))
          if (_display501(row['threadId']).isNotEmpty &&
              _display501(row['messageId']).isNotEmpty)
            {
              'botId': row['botId'],
              'threadId': row['threadId'],
              'messageId': row['messageId'],
              'title': _display501(row['title']),
              'snippet': _display501(row['snippet']),
              if (row['modified'] is num || row['atMs'] is num || row['timestamp'] is num)
                'modified': ((row['modified'] ?? row['atMs'] ?? row['timestamp']) as num).toInt(),
            }
      ];
    }),
    if (ticket.isLocal)
      run('file', () async {
        final page = await _frontend501.invokeMapMethod<String, Object?>(
            'getSurfaceSnapshot', {'surface': 'files'}).timeout(wait);
        if (page == null || page['error'] != null || page['files'] is! List) {
          throw const FormatException('files');
        }
        final files = _records501(page['files'])
            .where((row) =>
                row['originKind'] == 'workspace' &&
                hit(row['name']) &&
                !_display501(row['name']).startsWith('.'))
            .toList();
        limited |= files.length > 60 || page['loading'] == true;
        return [
          for (final row in files.take(60))
            {
              'title': _display501(row['name']),
              'snippet': _display501(row['origin']),
              'size': row['size'],
              'modified': row['modified'],
              'workspaceRoot': page['workspaceRoot'],
              'workspaceId': page['workspaceId'],
              'path': row['path'],
            }
        ];
      }),
    run('task', () async {
      final found = <MozeDataRow>[];
      final seen = <String>{};
      String? cursor;
      for (var n = 0; n < 4 && active(); n++) {
        final page = await _frontend501.invokeMapMethod<String, Object?>(
            'mozeWorkbench', {
          'action': 'list',
          if (cursor != null) 'cursor': cursor
        }).timeout(wait);
        if (page == null || page['tasks'] is! List) {
          throw const FormatException('tasks');
        }
        for (final row in _records501(page['tasks'])) {
          if (!hit(row['title']) &&
              !hit(row['botName']) &&
              !hit(row['status']) &&
              !hit(row['preview'])) {
            continue;
          }
          final id = _display501(row['threadId']);
          final bot = _display501(row['botId']);
          if (id.isEmpty || bot.isEmpty || !seen.add('$bot:$id')) continue;
          found.add({
            'title': _display501(row['title']),
            'threadId': id,
            'botId': bot,
            'snippet': [row['botName'], row['status']]
                .map(_display501)
                .where((v) => v.isNotEmpty)
                .join(' · ')
          });
        }
        if (page['cursor'] == null) break;
        final next = page['cursor'];
        if (next is! String || next.isEmpty || next == cursor) {
          throw const FormatException('cursor');
        }
        cursor = next;
        if (n == 3) limited = true;
      }
      return found;
    }),
  ]);
  if (!active() || !await ticket.verify() || !active()) {
    throw const FormatException('stale');
  }
  final filtered = filter.apply(MozePrivacyExclusions.shared
      .filterAllowedSearchHits(groups.expand((rows) => rows).toList()));
  return MozeLocalQuery(
      filtered, unavailable, limited,
      failures: List.unmodifiable(failures));
}

Future<void> openMozeSearchFile(
    MozeDataRow file, WorkspaceTicket ticket, bool Function() current) async {
  if (!current() || !ticket.isLocal || !await ticket.verify() || !current()) {
    return;
  }
  final page = await _frontend501.invokeMapMethod<String, Object?>(
      'getSurfaceSnapshot',
      {'surface': 'files'}).timeout(const Duration(seconds: 12));
  final path = file['path'];
  final root = file['workspaceRoot'];
  if (page == null ||
      page['error'] != null ||
      page['files'] is! List ||
      path is! String ||
      root is! String ||
      root.isEmpty ||
      !path.startsWith('$root/') ||
      page['workspaceRoot'] != root ||
      page['workspaceId'] != file['workspaceId'] ||
      file['size'] is! int ||
      file['modified'] is! int ||
      !_records501(page['files']).any((row) =>
          row['originKind'] == 'workspace' &&
          row['path'] == path &&
          row['size'] == file['size'] &&
          row['modified'] == file['modified'])) {
    throw const FormatException('stale_file');
  }
  if (!current() || !await ticket.verify() || !current()) return;
  await _frontend501.invokeMethod<void>('openFile', {
    'path': path,
    'workspaceRoot': root,
    'expectedSize': file['size'],
    'expectedModified': file['modified'],
    if (ticket.nativeEpoch != null) 'workspaceEpoch': ticket.nativeEpoch,
  });
}

/// Match the original text rather than indexing a normalized copy: lowercasing
/// can change the number of UTF-16 code units (for example, a dotted I).
class MozeHitText extends StatelessWidget {
  const MozeHitText(this.text,
      {required this.query, required this.lines, this.style, super.key});
  final String text;
  final String query;
  final int lines;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final needle = query.trim();
    if (needle.isEmpty || needle.length > 256) {
      return Text(text,
          style: style, maxLines: lines, overflow: TextOverflow.ellipsis);
    }
    final scheme = Theme.of(context).colorScheme;
    final match = TextStyle(
        color: scheme.onPrimaryContainer,
        backgroundColor: scheme.primaryContainer,
        fontWeight: FontWeight.w600);
    final ranges =
        RegExp(RegExp.escape(needle), caseSensitive: false, unicode: true)
            .allMatches(text)
            .take(32);
    final spans = <InlineSpan>[];
    int at = 0;
    for (final range in ranges) {
      if (range.start > at) {
        spans.add(TextSpan(text: text.substring(at, range.start)));
      }
      spans.add(
          TextSpan(text: text.substring(range.start, range.end), style: match));
      at = range.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return Text.rich(TextSpan(children: spans),
        style: style,
        maxLines: lines,
        overflow: TextOverflow.ellipsis,
        semanticsLabel: text);
  }
}

/// A result source is a filter over the current page, never a request to fetch
/// a remote device. Content type and origin can be combined independently.
class MozeSearchScopeBar extends StatelessWidget {
  const MozeSearchScopeBar(
      {required this.labels,
      required this.selected,
      required this.onSelected,
      super.key});
  final Map<String, String> labels;
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
      child: Row(children: [
        for (final entry in labels.entries)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: ChoiceChip(
              key: ValueKey('scope-${entry.key}'),
              label: Text(entry.value),
              labelStyle: MozeStyle.metadata(context).copyWith(
                  color: selected == entry.key
                      ? scheme.onPrimary
                      : scheme.onSurfaceVariant,
                  fontWeight: selected == entry.key
                      ? FontWeight.w600
                      : FontWeight.w400),
              selectedColor: scheme.primary,
              backgroundColor: scheme.surfaceContainerHigh,
              shape: const StadiumBorder(),
              side: BorderSide.none,
              showCheckmark: false,
              materialTapTargetSize: MaterialTapTargetSize.padded,
              selected: selected == entry.key,
              onSelected: (_) => onSelected(entry.key),
            ),
          ),
      ]),
    );
  }
}


class MozeSearchHitOrigin {
  const MozeSearchHitOrigin({
    required this.sourceKind,
    required this.deviceId,
    required this.deviceLabel,
    required this.workspaceScope,
    required this.workspaceLabel,
  });
  final String sourceKind;
  final String deviceId;
  final String deviceLabel;
  final String workspaceScope;
  final String workspaceLabel;

  bool get fromPhone => sourceKind == 'phone';
}

String _originText(Object? value) => value is String ? _display501(value) : '';

/// Resolve source device and workspace labels for any search row, including
/// older rows that predate the explicit metadata fields.
MozeSearchHitOrigin mozeSearchHitOrigin(
  Map<String, Object?> hit, {
  String? fallbackWorkspaceLabel,
}) {
  final source = _originText(hit['source']);
  final rawKind = _originText(hit['sourceKind']);
  final fromPhone = rawKind == 'phone' ||
      hit['grantId'] != null ||
      source.startsWith('phone:');
  var scope = _originText(hit['workspaceScope']);
  if (scope.isEmpty) scope = source;
  final kind = rawKind.isNotEmpty
      ? rawKind
      : fromPhone
          ? 'phone'
          : scope.startsWith('mac:')
              ? 'mac'
              : 'local';
  var deviceId = _originText(hit['sourceDeviceId']);
  if (deviceId.isEmpty) {
    if (fromPhone) {
      deviceId = _originText(hit['deviceId']);
      if (deviceId.isEmpty && source.startsWith('phone:')) {
        deviceId = source.substring('phone:'.length);
      }
    } else if (kind == 'mac' && scope.startsWith('mac:')) {
      deviceId = scope.substring(4);
    } else {
      deviceId = 'local';
    }
  }
  var deviceLabel = _originText(hit['sourceDeviceLabel']);
  if (deviceLabel.isEmpty) {
    if (fromPhone) {
      deviceLabel = deviceId;
    } else if (kind == 'mac') {
      deviceLabel = _originText(fallbackWorkspaceLabel);
      if (deviceLabel.isEmpty) deviceLabel = 'Mac · $deviceId';
    } else {
      deviceLabel = _originText(fallbackWorkspaceLabel);
    }
  }
  var workspaceLabel = _originText(hit['workspaceLabel']);
  if (workspaceLabel.isEmpty) {
    if (fromPhone) {
      workspaceLabel = deviceLabel.isNotEmpty ? deviceLabel : deviceId;
    } else {
      workspaceLabel = _originText(fallbackWorkspaceLabel);
      if (workspaceLabel.isEmpty) {
        workspaceLabel = kind == 'mac' ? 'Mac · $deviceId' : deviceLabel;
      }
    }
  }
  return MozeSearchHitOrigin(
    sourceKind: kind,
    deviceId: deviceId,
    deviceLabel: deviceLabel,
    workspaceScope: scope,
    workspaceLabel: workspaceLabel,
  );
}

String mozeSearchOriginDeviceText(MozeSearchHitOrigin origin,
        {required bool chinese}) =>
    origin.deviceLabel.isNotEmpty
        ? origin.deviceLabel
        : origin.fromPhone
            ? (chinese ? '手机' : 'Phone')
            : (chinese ? '此设备' : 'This device');

String mozeSearchOriginWorkspaceText(MozeSearchHitOrigin origin,
        {required bool chinese}) =>
    origin.workspaceLabel.isNotEmpty
        ? origin.workspaceLabel
        : (chinese ? '当前工作区' : 'Current workspace');

String mozeSearchKindLabel(String kind, {required bool chinese}) =>
    switch (kind) {
      'bot' => chinese ? '助手' : 'Bot',
      'thread' => chinese ? '会话' : 'Chat',
      'message' => chinese ? '消息' : 'Message',
      'file' => chinese ? '文件' : 'File',
      'task' => chinese ? '任务' : 'Task',
      'phone' => chinese ? '手机' : 'Phone',
      _ => chinese ? '全部' : 'All',
    };

/// Source device and workspace shown together on a search result, so two
/// devices with a similar thread title never look like the same place.
class MozeSearchOriginLabel extends StatelessWidget {
  const MozeSearchOriginLabel({
    super.key,
    required this.hit,
    this.fallbackWorkspaceLabel,
    this.showKind = true,
  });

  final Map<String, Object?> hit;
  final String? fallbackWorkspaceLabel;
  final bool showKind;

  @override
  Widget build(BuildContext context) {
    final chinese =
        Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final origin =
        mozeSearchHitOrigin(hit, fallbackWorkspaceLabel: fallbackWorkspaceLabel);
    final device = mozeSearchOriginDeviceText(origin, chinese: chinese);
    final workspace =
        mozeSearchOriginWorkspaceText(origin, chinese: chinese);
    final kind = _originText(hit['kind']);
    final kindLabel =
        kind.isEmpty ? '' : mozeSearchKindLabel(kind, chinese: chinese);
    final parts = [
      if (showKind && kindLabel.isNotEmpty) kindLabel,
      device,
      if (workspace.isNotEmpty && workspace != device) workspace,
    ];
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: parts.join(', '),
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(
                origin.fromPhone
                    ? Icons.phone_android_outlined
                    : origin.sourceKind == 'local'
                        ? Icons.devices_outlined
                        : Icons.computer_outlined,
                size: 15,
                color: origin.fromPhone ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                parts.join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: MozeStyle.metadata(context).copyWith(
                  color: origin.fromPhone
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Keeps the search term, filters and scroll offset while a result opens a
/// conversation and the person returns. Scoped by workspace; in-memory only.
class MozeSearchSession {
  MozeSearchSession({
    this.query = '',
    this.filter = 'all',
    this.origin = 'any',
    this.scrollOffset = 0,
  });
  String query;
  String filter;
  String origin;
  double scrollOffset;
}

class MozeSearchSessionStore {
  MozeSearchSessionStore._();
  static final _sessions = <String, MozeSearchSession>{};

  static MozeSearchSession of(String workspace) =>
      _sessions.putIfAbsent(workspace, MozeSearchSession.new);

  static void forget(String workspace) => _sessions.remove(workspace);

  static void clear() => _sessions.clear();
}

/// One page returned by the host message-history endpoint. The server already
/// supports around/before windows; the host bridge exposes them through
/// loadChatMessages (or getChatSnapshot with those arguments).
class MozeHistoryPage {
  const MozeHistoryPage({
    required this.messages,
    required this.hasMore,
    this.activeLeafId,
  });
  final List<MozeDataRow> messages;
  final bool hasMore;
  final String? activeLeafId;
}

/// Briefly highlights a located message without changing layout metrics or
/// adding motion when reduced motion is requested.
class MozeMessageHighlight extends StatelessWidget {
  const MozeMessageHighlight({
    super.key,
    required this.active,
    required this.child,
    this.highlightKey,
  });

  final bool active;
  final Widget child;
  final Key? highlightKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return AnimatedContainer(
      key: highlightKey,
      duration: reduced
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: active
            ? scheme.primary.withValues(
                alpha: scheme.brightness == Brightness.dark ? .20 : .12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppCorner.md),
      ),
      child: child,
    );
  }
}

/// Unified project search with optional time/device/project/type filters and
/// term matching (supports natural phrases like 第二版报价).
Future<MozeLocalQuery> mozeSearchProjectUnified(
  String query,
  WorkspaceTicket ticket,
  bool Function() current, {
  MozeSearchQueryFilter filter = const MozeSearchQueryFilter(),
  int? nowMs,
}) async {
  final plan = mozeParseSearchQuery(query, nowMs: nowMs);
  final effectiveFilter = MozeSearchQueryFilter(
    deviceId: filter.deviceId,
    kind: filter.kind,
    projectId: filter.projectId,
    fromMs: filter.fromMs ?? plan.fromMs,
    toMs: filter.toMs ?? plan.toMs,
  );
  final base = await mozeSearchWorkspace(
    query,
    ticket,
    current,
    filter: effectiveFilter,
    candidateKeywords: plan.retrievalKeywords,
  );
  final post = mozeUnifiedSearchPostFilter(
    hits: base.hits,
    query: query,
    filter: effectiveFilter,
    privacy: MozePrivacyExclusions.shared,
  );
  // Apply parsed device hint to real source device identity. 'Mac' on a phone
  // client never matches paired-phone hits just because the name matches.
  final merged = <Map<String, Object?>>[
    for (final h in post)
      if (!_deviceHintExcludes(h, plan.deviceHint, filter.deviceId)) h,
  ];
  return MozeLocalQuery(merged, base.unavailable, base.limited, failures: base.failures);
}

bool _deviceHintExcludes(Map<String, Object?> hit, String? deviceHint, String? explicitDeviceId) {
  if (deviceHint == null || deviceHint.isEmpty) return false;
  if (explicitDeviceId != null && explicitDeviceId.isNotEmpty) return false;
  final direct = '${hit['deviceId'] ?? ''}';
  final srcId = '${hit['sourceDeviceId'] ?? ''}';
  final srcKind = '${hit['sourceKind'] ?? ''}';
  if (deviceHint == 'mac') {
    if (direct.isNotEmpty || srcKind == 'phone') return true;
    if (srcId.isNotEmpty && srcId != 'local' && !srcId.toLowerCase().contains('mac')) return true;
  } else if (deviceHint == 'phone') {
    return direct.isEmpty && srcKind != 'phone';
  }
  return false;
}
