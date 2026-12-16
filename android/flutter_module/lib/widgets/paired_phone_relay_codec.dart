part of 'paired_phone_workspace.dart';

// The peer is a data source, never a source of Flutter routes, file paths,
// markup, selectable URIs or executable actions. Decode into local types
// before replacing anything on screen.
typedef _Body = Map<String, Object?>;
typedef _RelayMessage = ({String id, String role, String text});
typedef _Chat = ({
  String title,
  List<_RelayMessage> messages,
  String draft,
  List<String> attachmentNames,
  String? anchor
});
typedef _Folder = ({String id, String name});
typedef _PhoneFile = ({String id, String name, bool directory, int? size});
typedef _StagedFile = ({String name, String data, int size});
typedef _FeedItem = ({
  String id,
  String title,
  String state,
  String? bot,
  String? thread,
  String? hash
});
typedef _Session = ({String id, String label});

final _ticketPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
final _digestPattern = RegExp(r'^[a-f0-9]{64}$');
const _fileLimit = 256 * 1024;

Never _invalid() => throw const FormatException();

_Body _map(Object? raw, Set<String> permitted) {
  if (raw is! Map || raw.keys.any((k) => !permitted.contains(k))) _invalid();
  return Map<String, Object?>.from(raw);
}

String _relayId(Object? value) =>
    value is String && _id.hasMatch(value) ? value : _invalid();

bool _fits(String s, int limit) =>
    s.length <= limit && !s.contains('\x00') && utf8.encode(s).length <= limit;

String _plain(Object? value, int limit) =>
    value is String && _fits(value, limit) ? value : _invalid();

String _label(Object? value) =>
    _plain(value, 1024).replaceAll(_unsafe, ' ').trim();

String _filename(Object? value) {
  final name = _plain(value, 220);
  if (name.isEmpty ||
      name.length > 180 ||
      name != name.trim() ||
      name.startsWith('.') ||
      RegExp(r'[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]', unicode: true).hasMatch(name) ||
      name.contains('/') ||
      name.contains('\\') ||
      _unsafe.hasMatch(name)) {
    _invalid();
  }
  return name;
}

_StagedFile _fileBytes(Object? raw) {
  final map = _map(raw, {'name', 'data'});
  final name = _filename(map['name']);
  final data = _plain(map['data'], ((_fileLimit + 2) ~/ 3) * 4);
  final bytes = base64Decode(data);
  if (bytes.length > _fileLimit || base64Encode(bytes) != data) _invalid();
  return (name: name, data: data, size: bytes.length);
}

List<T> _rows<T>(
    Object? raw, Set<String> fields, T Function(_Body, String) decode,
    {bool scoped = false, int limit = 500}) {
  if (raw is! List || raw.length > limit) _invalid();
  final ids = <Object>{};
  return raw.map((value) {
    final map = _map(value, fields);
    final id = _relayId(map['id']);
    if (!ids.add(scoped ? (map['botId'], map['threadId'], id) : id)) _invalid();
    return decode(map, id);
  }).toList(growable: false);
}

// Legacy peers clip by UTF-16 unit. Current streamed replies stop on a
// complete UTF-8 scalar. A boundary is a warning, not proof of data loss.
bool _atRelayLimit(_RelayMessage message) {
  final text = message.text;
  if (text.length == 8191 || text.length == 8192) return true;
  return text.length >= 43689 && utf8.encode(text).length >= 131069;
}

_Chat _withPhoneAnchor(_Chat chat, String id) =>
    chat.messages.any((m) => m.id == id)
        ? (title: chat.title, messages: chat.messages, draft: chat.draft,
            attachmentNames: chat.attachmentNames, anchor: id)
        : chat;

bool _awaitingPhoneSave(int attempts) => attempts < 3;

_Chat _chatResult(_Body raw) {
  final body = _map(raw,
      {'title', 'messages', 'draft', 'anchor', 'attachmentNames', 'revision'});
  if (body.containsKey('revision')) _phoneDigest(body['revision']);
  final messages = _rows(body['messages'], {'id', 'role', 'text'}, (map, id) {
    final role = map['role'];
    if (role != 'assistant' && role != 'user') _invalid();
    final limit =
        role == 'assistant' && body.containsKey('revision') ? 131072 : 32768;
    return (id: id, role: role as String, text: _plain(map['text'], limit));
  }, limit: 64);
  final attachments =
      body.containsKey('attachmentNames') ? body['attachmentNames'] : const [];
  if (attachments is! List || attachments.length > 32) _invalid();
  final names = attachments.map((raw) {
    final name = _plain(raw, 720);
    if (name.length > 180 ||
        name.trim().isEmpty ||
        name.trim() != name ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains('\\') ||
        RegExp(r'[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]', unicode: true).hasMatch(name)) {
      _invalid();
    }
    return name;
  }).toList(growable: false);
  final anchor = body['anchor'];
  if (anchor != null && !messages.any((m) => m.id == anchor)) _invalid();
  return (
    title: _label(body['title']),
    messages: messages,
    draft: _plain(body['draft'], 8192),
    attachmentNames: names,
    anchor: anchor as String?
  );
}

List<_PhoneFile> _fileResult(_Body body) => _rows(
        _map(body, {'items', 'truncated'})['items'],
        {'id', 'name', 'directory', 'size'}, (map, id) {
      final directory = map['directory'], size = map['size'];
      if (directory is! bool || (size != null && (size is! int || size < 0))) {
        _invalid();
      }
      return (
        id: id,
        name: _filename(map['name']),
        directory: directory,
        size: size as int?
      );
    });

List<_FeedItem> _feedResult(_Body body, {required bool notices}) =>
    _rows(_map(body, {'items'})['items'], {
      'id',
      'title',
      'state',
      if (notices) ...['botId', 'threadId', 'reviewedSha256']
    }, (map, id) {
      final state = _label(map['state']);
      final digest = map['reviewedSha256'];
      final approval = notices && state == 'approval';
      if (digest != null &&
          (digest is! String || !_digestPattern.hasMatch(digest))) {
        _invalid();
      }
      return (
        id: id,
        title: _label(map['title']),
        state: state,
        bot: approval ? _relayId(map['botId']) : null,
        thread: approval ? _relayId(map['threadId']) : null,
        hash: digest as String?
      );
    }, scoped: notices);

void _receipt(_Body body, String key) {
  if (_map(body, {key})[key] != true) _invalid();
}
