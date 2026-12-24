import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'core/moze_diagnostics_log.dart';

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

class RemoteEditorSnapshot {
  const RemoteEditorSnapshot(this.value, this.revision);
  final TextEditingValue value;
  final String revision;

  static RemoteEditorSnapshot? parse(Map? data, String target, int seq) {
    if (data == null || data['target'] != target || data['seq'] != seq)
      return null;
    final text = data['text'],
        start = data['start'],
        count = data['count'],
        revision = data['revision'];
    if (text is! String ||
        start is! int ||
        count is! int ||
        revision is! String ||
        revision.isEmpty ||
        start < 0 ||
        count < 0 ||
        start > text.length ||
        count > text.length - start ||
        utf8.encode(text).length > 24000) return null;
    for (final i in [start, start + count]) {
      if (i > 0 && i < text.length && (text.codeUnitAt(i) & 0xfc00) == 0xdc00)
        return null;
    }
    return RemoteEditorSnapshot(
        TextEditingValue(
            text: text,
            selection:
                TextSelection(baseOffset: start, extentOffset: start + count)),
        revision);
  }
}

class RemoteEditSession extends ChangeNotifier {
  RemoteEditSession(this.app, TextEditingValue value, this.send, {this.read})
      : controller = TextEditingController.fromValue(value),
        _confirmed = value {
    controller.addListener(_changed);
  }
  final String app;
  final TextEditingController controller;
  final history = UndoHistoryController();
  final Future<bool> Function(Map<String, Object?>) send;
  final Future<RemoteEditorSnapshot?> Function()? read;
  TextEditingValue _confirmed;
  String? revision;
  Timer? _timer;
  bool _disposed = false, _adopting = false;
  int? _readingEpoch;
  Completer<bool>? _confirmation;
  int _epoch = 0;
  bool awaitingMac = false;
  bool busy = false;
  bool paused = false;
  bool tooLarge = false;
  bool get composing => !controller.value.composing.isCollapsed;
  bool get dirty => !_same(controller.value, _confirmed);
  static bool _same(TextEditingValue a, TextEditingValue b) =>
      a.text == b.text &&
      a.selection.start == b.selection.start &&
      a.selection.end == b.selection.end;

  // Never apply a delayed Mac read across even a cancelled phone composition.
  Future<void> refresh() async {
    if (_disposed ||
        paused ||
        _readingEpoch == _epoch ||
        read == null ||
        busy ||
        dirty ||
        composing) return;
    final epoch = _epoch;
    _readingEpoch = epoch;
    try {
      final result = await read!();
      if (_disposed || paused || busy || _epoch != epoch || dirty || composing)
        return;
      if (result == null) {
        if (!awaitingMac) {
          awaitingMac = true;
          notifyListeners();
        }
        return;
      }
      final recovered = awaitingMac;
      awaitingMac = false;
      revision = result.revision;
      if (_same(_confirmed, result.value)) {
        if (recovered) notifyListeners();
        return;
      }
      _confirmed = result.value;
      _adopting = true;
      try {
        controller.value = result.value;
      } finally {
        _adopting = false;
      }
      notifyListeners();
    } finally {
      if (_readingEpoch == epoch) _readingEpoch = null;
    }
  }

  // A pointer change invalidates older reads, even if the text did not change.
  void invalidateCursor() {
    _epoch++;
    _finishConfirmation(false);
  }

  void _finishConfirmation(bool ok) {
    final pending = _confirmation;
    _confirmation = null;
    pending?.complete(ok);
  }

  // Only the exact edit visible when Return was pressed may unlock that key.
  // Never queue a key through a pause, a new composition or a later edit.
  Future<bool> confirmForReturn() async {
    if (_disposed ||
        paused ||
        composing ||
        awaitingMac ||
        !controller.selection.isValid ||
        _confirmation != null) return false;
    if (!busy && !dirty) return true;
    final epoch = _epoch;
    final pending = _confirmation = Completer<bool>();
    if (!busy) unawaited(flush());
    final ok = await pending.future
        .timeout(const Duration(seconds: 3), onTimeout: () => false);
    if (_confirmation == pending) _confirmation = null;
    return ok &&
        !_disposed &&
        epoch == _epoch &&
        !busy &&
        !paused &&
        !dirty &&
        !composing &&
        !awaitingMac;
  }

  void _changed() {
    if (_adopting || paused || _disposed) return;
    invalidateCursor();
    if (busy || !dirty || !controller.selection.isValid || composing) {
      _timer?.cancel();
      _timer = null;
    } else {
      // Bounded batching: continuous typing must not defer a write indefinitely.
      _timer ??= Timer(const Duration(milliseconds: 36), flush);
    }
    notifyListeners();
  }

  void pause() {
    _timer?.cancel();
    _timer = null;
    paused = true;
    _finishConfirmation(false);
    if (!_disposed) notifyListeners();
  }

  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    if (_disposed ||
        paused ||
        busy ||
        !dirty ||
        composing ||
        !controller.selection.isValid) return;
    final value = controller.value;
    final event = remoteEditDelta(_confirmed, value);
    if (revision != null) event['revision'] = revision;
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
    } catch (e, st) {
          // Keep the phone draft. The write may already have reached the Mac.
          mozeLog.warn('remote_edit', 'caught exception in remote_edit.send', e, st);
        }
    if (_disposed) return;
    revision = null;
    if (!ok && !paused && read != null) {
      // Reconcile an uncertain write only by reading the same target and
      // sequence. No write retry, even when the transport timed out.
      try {
        final result = await read!();
        if (result != null && _same(value, result.value)) {
          ok = true;
          revision = result.revision;
        }
      } catch (e, st) {
          /* keep the local buffer */
          mozeLog.warn('remote_edit', 'caught exception in remote_edit._same', e, st);
        }
    }
    if (_disposed) return;
    busy = false;
    if (ok) {
      awaitingMac = false;
      _confirmed = value;
    }
    if (!ok || paused) {
      pause();
    } else if (dirty && !composing && controller.selection.isValid) {
      unawaited(flush());
    } else {
      _finishConfirmation(!dirty && !composing);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _finishConfirmation(false);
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
      this.close,
      this.escape,
      this.loading = false,
      this.waitingReturn = false,
      required this.live,
      required this.reload});
  final RemoteEditSession session;
  final VoidCallback? enter, close, escape;
  final bool loading, waitingReturn;
  final VoidCallback live;
  final VoidCallback reload;

  @override
  Widget build(BuildContext context) {
    String t(String en, String zh) =>
        Localizations.localeOf(context).languageCode == 'zh' ? zh : en;
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
        listenable: session,
        builder: (context, _) {
          final pending =
              loading || session.dirty || session.busy || session.composing;
          final paused = session.paused;
          final cannotReturn = loading ||
              waitingReturn ||
              session.composing ||
              session.awaitingMac;
          final state = paused
              ? t('Paused', '暂停')
              : session.composing
                  ? t('Typing', '输入中')
                  : pending
                      ? t('Syncing…', '同步中')
                      : session.awaitingMac
                          ? t('Waiting for Mac', '等待 Mac')
                          : t('Synced', '已同步');
          return Column(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
                height: 44,
                child: Row(children: [
                  if (close != null)
                    IconButton(
                        key: const ValueKey('remote-return-to-screen'),
                        tooltip: t('Hide keyboard', '收起键盘'),
                        onPressed: close,
                        icon:
                            const Icon(Icons.keyboard_hide_outlined, size: 20)),
                  Expanded(
                      child: Row(children: [
                    AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: paused
                                ? scheme.error
                                : session.awaitingMac
                                    ? const Color(0xFFE39731)
                                    : pending
                                        ? scheme.primary
                                        : const Color(0xFF23B685))),
                    const SizedBox(width: 7),
                    Expanded(
                        child: LayoutBuilder(
                            builder: (_, box) => Text(
                                box.maxWidth <
                                        MediaQuery.textScalerOf(context)
                                            .scale(110)
                                    ? state
                                    : '${session.app} · $state',
                                semanticsLabel: '${session.app} · $state',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: paused
                                        ? scheme.error
                                        : scheme.onSurface))))
                  ])),
                  if (paused)
                    TextButton(
                        style: TextButton.styleFrom(
                            minimumSize: const Size(44, 40),
                            padding: const EdgeInsets.symmetric(horizontal: 4)),
                        onPressed: () => Clipboard.setData(
                            ClipboardData(text: session.controller.text)),
                        child: Text(t('Copy', '复制'))),
                  IconButton(
                      key: const ValueKey('remote-reload'),
                      tooltip: t('Reload from Mac', '重新读取 Mac'),
                      onPressed: loading || pending && !paused ? null : reload,
                      icon: const Icon(Icons.refresh_rounded, size: 19)),
                  TextButton(
                      key: const ValueKey('remote-live-input'),
                      style: TextButton.styleFrom(
                          minimumSize: const Size(44, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 6)),
                      onPressed: loading || session.busy || (!paused && pending)
                          ? null
                          : live,
                      child: Text(t('Live', '实时'))),
                  if (!paused)
                    PopupMenuButton<String>(
                        tooltip: t('Edit', '编辑'),
                        icon: const Icon(Icons.more_horiz_rounded, size: 21),
                        onSelected: (action) {
                          if (loading || session.paused) return;
                          switch (action) {
                            case 'undo':
                              session.history.undo();
                            case 'redo':
                              session.history.redo();
                            case 'all':
                              session.controller.selection = TextSelection(
                                  baseOffset: 0,
                                  extentOffset: session.controller.text.length);
                            case 'esc':
                              escape?.call();
                          }
                        },
                        itemBuilder: (_) => [
                              PopupMenuItem(
                                  value: 'undo',
                                  enabled: session.history.value.canUndo,
                                  child: Text(t('Undo', '撤销'))),
                              PopupMenuItem(
                                  value: 'redo',
                                  enabled: session.history.value.canRedo,
                                  child: Text(t('Redo', '重做'))),
                              PopupMenuItem(
                                  value: 'all',
                                  child: Text(t('Select all', '全选'))),
                              if (escape != null)
                                PopupMenuItem(
                                    value: 'esc',
                                    enabled: !pending,
                                    child: const Text('Esc')),
                            ]),
                ])),
            if (paused)
              Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                      session.tooLarge
                          ? t('Too long · Copy to keep', '文字过长，可复制保留')
                          : t('Paused · Check Mac before reloading',
                              '修改已保留在手机上。请核对 Mac 后再重载。'),
                      style: TextStyle(fontSize: 13, color: scheme.error))),
            Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: scheme.surfaceContainerLowest,
                        borderRadius: BorderRadius.circular(26),
                        boxShadow: [
                          BoxShadow(
                              color: scheme.shadow.withValues(alpha: .055),
                              blurRadius: 10,
                              offset: const Offset(0, 2))
                        ],
                        border: Border.all(
                            color:
                                scheme.outlineVariant.withValues(alpha: .55))),
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                              child: TextField(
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
                            maxLines:
                                MediaQuery.sizeOf(context).height < 450 ? 2 : 4,
                            style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: 16,
                                height: 1.4),
                            decoration: InputDecoration.collapsed(
                                    hintText: t('Edit Mac text', '编辑 Mac 上的文字'),
                                    hintStyle: TextStyle(
                                        color: scheme.onSurfaceVariant))
                                .copyWith(
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 15),
                                    isCollapsed: false,
                                    isDense: true,
                                    filled: false,
                                    border: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    enabledBorder: InputBorder.none),
                          )),
                          if (!paused)
                            SizedBox.square(
                              dimension: 52,
                              child: IconButton(
                                key: const ValueKey('remote-mac-return'),
                                tooltip: t('Return on Mac', 'Mac 回车'),
                                style: IconButton.styleFrom(
                                  backgroundColor: Colors.transparent,
                                  padding: EdgeInsets.zero,
                                  shape: const CircleBorder(),
                                ),
                                onPressed: cannotReturn ? null : enter,
                                icon: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: cannotReturn
                                        ? scheme.surfaceContainerHighest
                                        : scheme.primary,
                                    shape: BoxShape.circle,
                                  ),
                                  child: SizedBox.square(
                                      dimension: 38,
                                      child: waitingReturn
                                          ? const Padding(
                                              padding: EdgeInsets.all(10),
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2))
                                          : Icon(Icons.keyboard_return_rounded,
                                              size: 20,
                                              color: cannotReturn
                                                  ? scheme.onSurfaceVariant
                                                  : scheme.onPrimary)),
                                ),
                              ),
                            ),
                        ]))),
          ]);
        });
  }
}
