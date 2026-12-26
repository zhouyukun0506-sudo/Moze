import 'package:material_ui/material_ui.dart';
import '../../core/moze_bridge.dart';
import 'iui_tokens.dart';

/// Grapheme boundaries keep composed accents and family emoji intact.
/// Bound the diff matrix. Very long passages use common ends only.
List<(int, String)> revisionRuns(String before, String after) {
  final hasCjk = RegExp(r'[\u3000-\u9fff]').hasMatch(before + after);
  final useWords =
      !hasCjk && (before.contains(RegExp(r'\s')) || after.contains(RegExp(r'\s')));
  final a = useWords
      ? RegExp(r'\S+|\s+').allMatches(before).map((m) => m.group(0)!).toList()
      : before.characters.toList();
  final b = useWords
      ? RegExp(r'\S+|\s+').allMatches(after).map((m) => m.group(0)!).toList()
      : after.characters.toList();
  int start = 0, x = a.length, y = b.length;
  while (start < x && start < y && a[start] == b[start]) {
    start++;
  }
  while (x > start && y > start && a[x - 1] == b[y - 1]) {
    x--;
    y--;
  }
  final runs = <(int, String)>[];
  void add(int mode, String text) {
    if (text.isEmpty) return;
    if (runs.isNotEmpty && runs.last.$1 == mode) {
      runs.last = (mode, runs.last.$2 + text);
    } else {
      runs.add((mode, text));
    }
  }

  add(0, a.take(start).join());
  final m = x - start, n = y - start;
  if (m + n > 1200 || m * n > 90000) {
    add(-1, a.sublist(start, x).join());
    add(1, b.sublist(start, y).join());
  } else {
    final d = List.generate(m + 1, (_) => List.filled(n + 1, 0));
    for (int i = m - 1; i >= 0; i--) {
      for (int j = n - 1; j >= 0; j--) {
        final down = d[i + 1][j], right = d[i][j + 1];
        d[i][j] = a[start + i] == b[start + j]
            ? 1 + d[i + 1][j + 1]
            : (down > right ? down : right);
      }
    }
    int i = 0, j = 0;
    while (i < m || j < n) {
      if (i < m && j < n && a[start + i] == b[start + j]) {
        add(0, a[start + i++]);
        j++;
      } else if (j == n || (i < m && d[i + 1][j] >= d[i][j + 1])) {
        add(-1, a[start + i++]);
      } else {
        add(1, b[start + j++]);
      }
    }
  }
  add(0, a.skip(x).join());
  return runs;
}

class IuiRevision extends StatelessWidget {
  const IuiRevision(
      {super.key,
      required this.before,
      required this.after,
      required this.mode,
      required this.select});
  final String before, after;
  final int mode;
  final ValueChanged<int> select;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), c = theme.colorScheme;
    String t(String e, String z) => mozeT(context, e, z);
    final labels = [
      t('Revision', '修改稿'),
      t('Original', '原文'),
      t('Changes', '改动')
    ];
    final runs = revisionRuns(before, after);
    final hasCjk = RegExp(r'[\u3000-\u9fff]').hasMatch(before + after);
    final spans = <TextSpan>[];
    for (var i = 0; i < runs.length; i++) {
      final (op, part) = runs[i];
      if (i > 0 && !hasCjk) {
        final (prevOp, prevPart) = runs[i - 1];
        if (prevOp != 0 &&
            op != 0 &&
            prevOp != op &&
            !prevPart.endsWith(' ') &&
            !part.startsWith(' ')) {
          spans.add(const TextSpan(text: ' '));
        }
      }
      spans.add(TextSpan(
          text: part,
          semanticsLabel: op == 0
              ? null
              : '${op < 0 ? t("Removed", "删除") : t("Added", "新增")} $part',
          style: op == 0
              ? null
              : TextStyle(
                  color: op < 0 ? c.error : c.primary,
                  decoration: op < 0
                      ? TextDecoration.lineThrough
                      : TextDecoration.underline,
                  decorationColor: op < 0 ? c.error : c.primary)));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (mode == 2)
        SelectableText.rich(TextSpan(children: spans),
            style: theme.textTheme.bodyLarge?.copyWith(height: 1.55))
      else
        SelectableText(mode == 1 ? before : after,
            style: theme.textTheme.bodyLarge?.copyWith(height: 1.55)),
      if (before != after)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final i in [1, 2, 0])
                IuiQuietChip(
                  dense: true,
                  leading: i == 2
                      ? const Icon(Icons.compare_arrows, size: 15)
                      : null,
                  label: labels[i],
                  selected: mode == i,
                  onTap: () => select(i),
                ),
            ],
          ),
        )
    ]);
  }
}
