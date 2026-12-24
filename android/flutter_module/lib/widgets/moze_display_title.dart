/// Keep machine-generated attachment tags out of titles, including truncated
/// previews. Only the displayed text changes. The original message stays intact.
String mozeDisplayTitle(Object? raw, {required bool chinese}) {
  final value = '${raw ?? ''}'.trim();
  if (value == 'New thread' || value == 'New conversation') {
    return chinese ? '新会话' : 'New conversation';
  }
  final tag =
      RegExp(r'<attached-(image|file)\s+path\s*=', caseSensitive: false);
  final first = tag.firstMatch(value);
  if (first == null) return value;
  final caption = value.substring(0, first.start).trim();
  if (caption.isNotEmpty) return caption;
  final names = tag.allMatches(value);
  if (names.length > 1)
    return chinese ? '${names.length} 个附件' : '${names.length} attachments';
  if (first[1]?.toLowerCase() == 'image')
    return chinese ? '图片附件' : 'Image attachment';
  return chinese ? '文件附件' : 'File attachment';
}
