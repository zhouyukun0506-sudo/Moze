import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

// Android and AX both address strings by UTF-16 offsets. Never split a surrogate pair.
Map<String, Object?> remoteEditDelta(TextEditingValue a, TextEditingValue b) {
  final old = a.text, next = b.text;
  int start = 0, end = old.length, tail = next.length;
  bool low(String s, int i) =>
      i < s.length && (s.codeUnitAt(i) & 0xfc00) == 0xdc00;
  while (start < end &&
      start < tail &&
      old.codeUnitAt(start) == next.codeUnitAt(start)) {
    start++;
  }
  if (start > 0 && (low(old, start) || low(next, start))) start--;
  while (end > start &&
      tail > start &&
      old.codeUnitAt(end - 1) == next.codeUnitAt(tail - 1)) {
    end--;
    tail--;
  }
  if (end < old.length && low(old, end)) {
    end++;
    tail++;
  }
  return {
    'type': 'edit',
    'from': start,
    'length': end - start,
    'insert': next.substring(start, tail),
    'start': b.selection.start,
    'count': b.selection.end - b.selection.start,
  };
}

class RemoteEditSession extends ChangeNotifier {
  RemoteEditSession(this.app, TextEditingValue value, this.send)
      : controller = TextEditingController.fromValue(value),
        _confirmed = value {
    controller.addListener(_changed);
  }
  final String app;
  final TextEditingController controller;
  final history = UndoHistoryController();
  final Future<bool> Function(Map<String, Object?>) send;
  TextEditingValue _confirmed;
  Timer? _timer;
  bool _disposed = false;
  bool busy = false;
  bool paused = false;
  bool tooLarge = false;

  bool get dirty {
    final value = controller.value;
    return value.text != _confirmed.text ||
        value.selection.start != _confirmed.selection.start ||
        value.selection.end != _confirmed.selection.end;
  }

  void _changed() {
    _timer?.cancel();
    if (paused || _disposed) return;
    if (!busy &&
        dirty &&
        controller.selection.isValid &&
        controller.value.composing.isCollapsed) {
      _timer = Timer(const Duration(milliseconds: 65), flush);
    }
    notifyListeners();
  }

  void pause() {
    _timer?.cancel();
    paused = true;
    if (!_disposed) notifyListeners();
  }

  Future<void> flush() async {
    _timer?.cancel();
    final value = controller.value;
    if (paused ||
        busy ||
        _disposed ||
        !dirty ||
        !value.selection.isValid ||
        !value.composing.isCollapsed) return;
    final event = remoteEditDelta(_confirmed, value);
    if (utf8.encode(value.text).length > 24000 ||
        utf8.encode(jsonEncode(event)).length > 48000) {
      tooLarge = true;
      pause();
      return;
    }
    busy = true;
    notifyListeners();
    var ok = false;
    try {
      ok = await send(event);
    } catch (_) {
      // Keep the phone draft. The write may already have reached the Mac.
    }
    if (_disposed) return;
    busy = false;
    if (ok) _confirmed = value;
    if (!ok || paused) {
      pause();
    } else {
      _changed();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    history.dispose();
    controller.dispose();
    super.dispose();
  }
}

class RemoteEditField extends StatelessWidget {
  const RemoteEditField(
      {super.key,
      required this.session,
      this.enter,
      this.loading = false,
      required this.live,
      required this.reload});
  final RemoteEditSession session;
  final VoidCallback? enter;
  final bool loading;
  final VoidCallback live;
  final VoidCallback reload;

  @override
  Widget build(BuildContext context) {
    String t(String en, String zh) =>
        Localizations.localeOf(context).languageCode == 'zh' ? zh : en;
    return ListenableBuilder(
        listenable: session,
        builder: (context, _) {
          final pending = loading || session.dirty || session.busy;
          final paused = session.paused;
          return Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(
                  child: Text(
                      paused
                          ? session.tooLarge
                              ? t('Too long · Copy to keep', '文字过长，可复制保留')
                              : t('Paused · Check Mac before reloading',
                                  '同步暂停，请核对 Mac 后再重载')
                          : '${session.app} · ${pending ? t("Syncing…", "同步中…") : t("Synced", "已同步")}',
                      style: TextStyle(
                          color:
                              paused ? const Color(0xFFFFCD80) : Colors.white70,
                          fontSize: 13),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis)),
              if (paused)
                TextButton(
                    onPressed: () => Clipboard.setData(
                        ClipboardData(text: session.controller.text)),
                    child: Text(t('Copy', '复制'))),
              TextButton(
                  key: const ValueKey('remote-reload'),
                  onPressed: loading || (pending && !paused) ? null : reload,
                  child: Text(t('Reload', '重载'))),
              TextButton(
                  key: const ValueKey('remote-live-input'),
                  onPressed: loading || session.busy || (!paused && pending)
                      ? null : live,
                  child: Text(paused ? t('Live input', '实时输入') : t('Live', '实时'))),
            ]),
            TextField(
              key: const ValueKey('mac-synced-editor'),
              controller: session.controller,
              autofocus: true,
              undoController: session.history,
              readOnly: paused || loading,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              smartQuotesType: SmartQuotesType.disabled,
              smartDashesType: SmartDashesType.disabled,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              minLines: 1,
              maxLines: 3,
              style: const TextStyle(color: Colors.white, fontSize: 16),
              decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: const Color(0xFF1F2530),
                  hintText: t('Edit Mac text', '编辑 Mac 上的文字'),
                  hintStyle: const TextStyle(color: Colors.white54),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none)),
            ),
            if (!paused)
              Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
                ValueListenableBuilder<UndoHistoryValue>(
                    valueListenable: session.history,
                    builder: (context, state, _) => Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                              tooltip: t('Undo', '撤销'),
                              onPressed: state.canUndo && !loading
                                  ? session.history.undo
                                  : null,
                              icon: const Icon(Icons.undo_rounded),
                              color: Colors.white),
                          IconButton(
                              tooltip: t('Redo', '重做'),
                              onPressed: state.canRedo && !loading
                                  ? session.history.redo
                                  : null,
                              icon: const Icon(Icons.redo_rounded),
                              color: Colors.white),
                        ])),
                TextButton(
                    onPressed: loading
                        ? null
                        : () => session.controller.selection = TextSelection(
                            baseOffset: 0,
                            extentOffset: session.controller.text.length),
                    child: Text(t('Select all', '全选'))),
                TextButton(
                    key: const ValueKey('remote-mac-return'),
                    onPressed: pending ? null : enter,
                    child: Text(t('Mac ↵', 'Mac 回车'))),
              ]),
          ]);
        });
  }
}
