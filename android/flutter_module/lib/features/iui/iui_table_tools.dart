String csvEscapeCell(String raw) {
  final needsQuote = raw.contains(',') ||
      raw.contains('"') ||
      raw.contains('\n') ||
      raw.contains('\r') ||
      raw.startsWith(' ') ||
      raw.endsWith(' ');
  if (!needsQuote) return raw;
  return '"${raw.replaceAll('"', '""')}"';
}

String buildCsv(List<List<String>> rows) =>
    [for (final row in rows) row.map(csvEscapeCell).join(',')].join('\n');

List<List<String>> parseCsvTable(String input) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var inQuotes = false;
  var i = 0;
  var touchedRow = false;
  while (i < input.length) {
    final ch = input[i];
    if (inQuotes) {
      if (ch == '"') {
        if (i + 1 < input.length && input[i + 1] == '"') {
          cell.write('"');
          i += 2;
          continue;
        }
        inQuotes = false;
        i++;
        continue;
      }
      cell.write(ch);
      i++;
      continue;
    }
    if (ch == '"') {
      inQuotes = true;
      touchedRow = true;
      i++;
      continue;
    }
    if (ch == ',') {
      row.add(cell.toString());
      cell.clear();
      touchedRow = true;
      i++;
      continue;
    }
    if (ch == '\n' || ch == '\r') {
      if (ch == '\r' && i + 1 < input.length && input[i + 1] == '\n') i++;
      if (touchedRow || cell.isNotEmpty || row.isNotEmpty) {
        row.add(cell.toString());
        rows.add(row);
      }
      row = <String>[];
      cell.clear();
      touchedRow = false;
      i++;
      continue;
    }
    cell.write(ch);
    touchedRow = true;
    i++;
  }
  if (inQuotes) throw const FormatException('unterminated csv quote');
  if (touchedRow || cell.isNotEmpty || row.isNotEmpty) {
    row.add(cell.toString());
    rows.add(row);
  }
  return rows;
}

/// Cleans a numeric string for formula evaluation: trims whitespace and
/// removes thousand separators / currency symbols when followed by digits.
String cleanNumericLikeText(String raw) {
  final t = raw.trim().replaceAll(',', '').replaceAll('，', '');
  if (RegExp(r'^[¥$€£]?\s*-?\d+(\.\d+)?$').hasMatch(t)) {
    return t.replaceAll(RegExp(r'^[¥$€£]\s*'), '');
  }
  return raw.trim();
}
