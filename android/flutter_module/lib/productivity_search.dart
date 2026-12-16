part of 'productivity_501.dart';

final _device501 = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');
final _ticket501 = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
final _unsafe501 = RegExp(r'[\p{Cc}\p{Cf}\p{Cs}\p{Zl}\p{Zp}]', unicode: true);

class MozeLocalQuery {
  const MozeLocalQuery(this.hits, this.unavailable, this.limited);
  final List<MozeDataRow> hits;
  final List<String> unavailable;
  final bool limited;
}

/// Never background-query an unselected phone. The caller explicitly requests
/// one bounded projection. The phone is authoritative; all reads fail closed
/// on grant expiry, downgrade, pairing change or a hidden/abandoned screen.
class MozePhoneQuery {
  MozePhoneQuery(
      {required this.id, required this.grant, required this.current});
  final String id, grant;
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
        result.add({
          ...MozeDataRow.from(item),
          'deviceId': id,
          'grantId': grant,
          'source': 'phone:$id'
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
    String query, WorkspaceTicket ticket, bool Function() current) async {
  final key = query.toLowerCase().trim();
  final unavailable = <String>[];
  var limited = false;
  const wait = Duration(seconds: 12);
  if (key.isEmpty || key.length > 256 || !current() || !ticket.isCurrent) {
    throw const FormatException('query');
  }
  bool active() => current() && ticket.isCurrent;
  bool hit(Object? label) => _display501(label).toLowerCase().contains(key);
  Future<List<MozeDataRow>> run(
      String kind, Future<List<MozeDataRow>> Function() load) async {
    if (!active()) return [];
    try {
      final found = await load();
      return [
        for (final row in found) {...row, 'source': ticket.scope, 'kind': kind}
      ];
    } catch (_) {
      unavailable.add(kind);
      return [];
    }
  }

  final groups = await Future.wait([
    run('message', () async {
      final rows = await _frontend501.invokeListMethod<Object?>(
          'searchMessages', {'query': query}).timeout(wait);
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
              'snippet': _display501(row['snippet'])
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
  return MozeLocalQuery(
      groups.expand((rows) => rows).toList(), unavailable, limited);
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
