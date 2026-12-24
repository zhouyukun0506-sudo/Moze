import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class RemoteKeyboard extends StatefulWidget {
  const RemoteKeyboard(
      {super.key,
      required this.send,
      required this.draft,
      this.secure = false,
      required this.ready});

  final Future<bool> Function(Map<String, Object?> event) send;
  final TextEditingController draft;
  final bool ready;
  final bool secure;

  @override
  State<RemoteKeyboard> createState() => _RemoteKeyboardState();
}

class _RemoteKeyboardState extends State<RemoteKeyboard>
    with WidgetsBindingObserver {
  // An empty Android Editable cannot report deleteSurroundingText. Keep a local
  // sentinel so soft-keyboard backspace always has one character to remove.
  static const _anchor = '\u200B';
  static const _empty = TextEditingValue(
      text: _anchor, selection: TextSelection.collapsed(offset: 1));
  final _live = TextEditingController.fromValue(_empty);
  final _focus = FocusNode();
  final _modifiers = <String>{};
  Timer? _repeat;
  bool _composing = false;
  bool _resetting = false;
  bool _sending = false;
  bool _showRefocus = false;
  bool _recoveryPending = false;
  bool _needsFocusConfirm = false;
  late bool _direct;

  @override
  void initState() {
    super.initState();
    _direct = widget.secure || widget.draft.text.isEmpty;
    WidgetsBinding.instance.addObserver(this);
    _focus.addListener(_focusChanged);
    _live.addListener(_edited);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // The previous live field can hand its kept text to the draft while
      // this state is mounting (the target token changed during re-confirm).
      // Show that text in Draft mode so the person reviews and sends it.
      if (_direct &&
          !widget.secure &&
          widget.draft.text.isNotEmpty &&
          _livePendingText.isEmpty) {
        setState(() {
          _direct = false;
          _composing = false;
          _recoveryPending = false;
          _needsFocusConfirm = false;
        });
      }
    });
  }

  @override
  void didUpdateWidget(RemoteKeyboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.ready) {
      _repeat?.cancel();
      if (oldWidget.ready &&
          _direct &&
          (widget.secure ||
              _composing ||
              !_focus.hasFocus ||
              _livePendingText.isNotEmpty)) {
        // Losing the connection mid-session must never auto-send kept text
        // when the picture returns. The Mac focus may have moved during a
        // quality switch, window switch or reconnect; ask the person first.
        _recoveryPending = true;
        _needsFocusConfirm = true;
      }
      if (_modifiers.isNotEmpty) {
        _modifiers.clear();
        if (mounted) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() {});
          });
        }
      }
    }
    if (widget.ready && !oldWidget.ready) {
      if (_recoveryPending) {
        _recoveryPending = false;
        _needsFocusConfirm = true;
      } else if (!_needsFocusConfirm) {
        _sendPendingIfFocused();
      }
    }
    _refreshPendingUi();
  }

  void _sendPendingIfFocused() {
    if (!_direct ||
        _composing ||
        _needsFocusConfirm ||
        !widget.ready ||
        !_focus.hasFocus) {
      return;
    }
    final value = _live.value;
    if (value.composing.isValid && !value.composing.isCollapsed) return;
    final raw = value.text;
    final text = raw.startsWith(_anchor) ? raw.substring(1) : raw;
    if (text.isEmpty) return;
    _sendCommitted(text);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _repeat?.cancel();
      if (_modifiers.isNotEmpty && mounted) {
        setState(_modifiers.clear);
      }
      _refreshPendingUi();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _repeat?.cancel();
    _focus.removeListener(_focusChanged);
    // Keep committed live text when the drawer closes or the target changes;
    // the page shows it again as a draft with an explicit send action.
    if (_direct && !widget.secure) {
      final pending = _livePendingText;
      if (pending.isNotEmpty && widget.draft.text.isEmpty) {
        widget.draft.text = pending;
      }
    }
    _live.dispose();
    _focus.dispose();
    super.dispose();
  }

  int _deleting = 0;
  void _key(String name, {List<String>? modifiers, bool repeat = false}) {
    if (!widget.ready || _needsFocusConfirm || _composing) return;
    final flags = modifiers ?? _modifiers.toList();
    if (repeat && _deleting >= 5) return;
    if (repeat) _deleting++;
    unawaited(widget
        .send({
          'type': 'key',
          'key': name,
          if (flags.isNotEmpty) 'modifiers': flags
        })
        .then<void>((_) {}, onError: (_) {})
        .whenComplete(() {
          if (repeat) _deleting--;
        }));
  }

  String get _livePendingText {
    final raw = _live.value.text;
    return raw.startsWith(_anchor) ? raw.substring(1) : raw;
  }

  void _refreshPendingUi() {
    final show = _direct &&
        _livePendingText.isNotEmpty &&
        (!_focus.hasFocus || !widget.ready);
    if (show == _showRefocus) return;
    if (!mounted) {
      _showRefocus = show;
      return;
    }
    setState(() => _showRefocus = show);
  }

  void _focusChanged() {
    if (!mounted) return;
    _refreshPendingUi();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshPendingUi();
    });
  }

  void _edited() {
    if (_resetting || !_direct) return;
    final value = _live.value;
    final wasComposing = _composing;
    _composing = value.composing.isValid && !value.composing.isCollapsed;
    if (_needsFocusConfirm) {
      // Keep the candidate or kept text local until the person confirms the
      // Mac focus after a recovery. Nothing is dropped or sent early.
      _refreshPendingUi();
      return;
    }
    if (_composing) {
      // Composition text stays local until the IME confirms a candidate.
      _refreshPendingUi();
      return;
    }
    if (value == _empty) {
      _refreshPendingUi();
      return;
    }
    final raw = value.text;
    final text = raw.startsWith(_anchor) ? raw.substring(1) : raw;
    if (text.isEmpty) {
      _resetting = true;
      _live.value = _empty;
      _resetting = false;
      if (raw.isEmpty && _focus.hasFocus && widget.ready && !wasComposing) {
        _key('backspace');
      }
      _refreshPendingUi();
      return;
    }
    if (!_focus.hasFocus || !widget.ready) {
      // Keep the confirmed text in the field. It is sent once after the user
      // re-focuses or the connection recovers; nothing is dropped or replayed.
      _refreshPendingUi();
      return;
    }
    _sendCommitted(text);
  }

  void _sendCommitted(String text) {
    if (text.isEmpty) return;
    _resetting = true;
    _live.value = _empty;
    _resetting = false;
    if (text == '\n' || text == '\r') {
      _key('return');
    } else if (_modifiers.isNotEmpty &&
        RegExp(r'^[a-zA-Z0-9]$').hasMatch(text)) {
      _key(text.toLowerCase());
    } else if (widget.secure && text.length > 20) {
      _tooLong();
    } else if (utf8.encode(jsonEncode(text)).length <= 48000) {
      unawaited(widget.send({'type': 'text', 'text': text}).then((ok) {
        if (!ok && mounted) _restoreUnsentText(text);
      }, onError: (_) {
        if (mounted) _restoreUnsentText(text);
      }));
    } else {
      widget.draft.text = text;
      setState(() => _direct = false);
      _tooLong();
    }
    _refreshPendingUi();
  }

  void _restoreUnsentText(String text) {
    if (text.isEmpty) return;
    if (widget.draft.text.length + text.length < 48000) {
      widget.draft.text = widget.draft.text + text;
    }
    setState(() {
      _direct = false;
      _composing = false;
    });
    _refreshPendingUi();
  }

  void _resumePending() {
    // Only re-focus. Kept text is never sent until the IME confirms a candidate
    // in this focused field (or the person uses Draft and Send).
    _focus.requestFocus();
    if (!widget.ready && mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(_t(
              'Waiting for the Mac connection. Text is kept on this phone.',
              '正在等待 Mac 连接，文字已保留在本机。'))));
    }
    _refreshPendingUi();
  }

  void _confirmRecoveryFocus() {
    if (!widget.ready || !_needsFocusConfirm) return;
    setState(() {
      _needsFocusConfirm = false;
      _recoveryPending = false;
    });
    _focus.requestFocus();
    _refreshPendingUi();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.ready || _needsFocusConfirm) return;
      _sendPendingIfFocused();
    });
  }

  void _toggleDirect() {
    if (_sending) return;
    if (_direct) {
      final pending = _livePendingText;
      if (pending.isNotEmpty) {
        widget.draft.text = widget.draft.text.isEmpty
            ? pending
            : '${widget.draft.text}\n$pending';
      }
    }
    setState(() {
      _direct = !_direct;
      _modifiers.clear();
      _composing = false;
      _resetting = true;
      _live.value = _empty;
      _resetting = false;
      _showRefocus = false;
      _recoveryPending = false;
      _needsFocusConfirm = false;
    });
    _focus.requestFocus();
  }

  String _t(String en, String zh) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  void _tooLong() {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(_t(
            'Send in smaller parts or upload a file.', '文字过长，请分段发送或上传文件。'))));
  }

  Future<void> _submit() async {
    final text = widget.draft.text;
    if (_sending ||
        !widget.ready ||
        text.isEmpty ||
        !widget.draft.value.composing.isCollapsed) return;
    if (utf8.encode(jsonEncode(text)).length > 48000) {
      _tooLong();
      return;
    }
    setState(() => _sending = true);
    var ok = false;
    try {
      ok = await widget.send({'type': 'paste', 'text': text});
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (ok && widget.draft.text == text) widget.draft.clear();
    setState(() {
      _sending = false;
      if (ok && widget.draft.text.isEmpty) _direct = true;
    });
    _focus.requestFocus();
  }

  ColorScheme get _colors => Theme.of(context).colorScheme;

  Widget _button(String text, VoidCallback action,
          {bool selected = false, Key? key}) =>
      Padding(
          padding: const EdgeInsets.only(right: 5),
          child: TextButton(
            key: key,
            onPressed: action,
            style: TextButton.styleFrom(
                minimumSize: const Size(44, 40),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: selected
                    ? _colors.primary.withValues(alpha: .10)
                    : _colors.surfaceContainerLow,
                foregroundColor: selected ? _colors.primary : _colors.onSurface,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18))),
            child: text == '↩'
                ? Icon(Icons.keyboard_return_rounded,
                    size: 19, semanticLabel: _t('Return on Mac', 'Mac 回车'))
                : Text(text),
          ));

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (_direct && _needsFocusConfirm && widget.ready)
        Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(children: [
              Expanded(
                  child: Text(
                      _t('Connection restored. Confirm the Mac field is still focused before sending.',
                          '连接已恢复。请确认 Mac 上仍是同一个输入框，再继续发送。'),
                      key: const ValueKey('remote-keyboard-recovery-hint'),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: _colors.onSurfaceVariant, fontSize: 12))),
              TextButton(
                  key: const ValueKey('remote-keyboard-confirm-focus'),
                  onPressed: _confirmRecoveryFocus,
                  style: TextButton.styleFrom(
                      foregroundColor: _colors.primary,
                      minimumSize: const Size(48, 36)),
                  child: Text(_t('Confirm focus', '确认焦点'))),
            ]))
      else if (_showRefocus)
        Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(children: [
              Expanded(
                  child: Text(
                      _t('Text kept on this phone. Refocus to send.',
                          '文字已保留在本机，重新聚焦后发送。'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: _colors.onSurfaceVariant, fontSize: 12))),
              TextButton(
                  key: const ValueKey('remote-keyboard-refocus'),
                  onPressed: _resumePending,
                  style: TextButton.styleFrom(
                      foregroundColor: _colors.primary,
                      minimumSize: const Size(48, 36)),
                  child: Text(_t('Refocus', '重新聚焦'))),
            ])),
      Row(children: [
        if (widget.secure)
          Padding(
              padding: EdgeInsets.all(8),
              child: Icon(Icons.lock_outline, color: _colors.onSurfaceVariant))
        else
          _button(_direct ? _t('Live', '实时') : _t('Draft', '草稿'), _toggleDirect,
              selected: _direct, key: const ValueKey('remote-input-mode')),
        Expanded(
            child: Focus(
          onFocusChange: (_) => _refreshPendingUi(),
          onKeyEvent: (_, event) {
            if (!_direct ||
                _needsFocusConfirm ||
                !_live.value.composing.isCollapsed ||
                event is KeyUpEvent) {
              return KeyEventResult.ignored;
            }
            final key = {
              LogicalKeyboardKey.backspace: 'backspace',
              LogicalKeyboardKey.delete: 'delete',
              LogicalKeyboardKey.enter: 'return',
              LogicalKeyboardKey.arrowLeft: 'left',
              LogicalKeyboardKey.arrowRight: 'right',
              LogicalKeyboardKey.arrowUp: 'up',
              LogicalKeyboardKey.arrowDown: 'down',
            }[event.logicalKey];
            if (key == null) return KeyEventResult.ignored;
            _key(key);
            return KeyEventResult.handled;
          },
          child: Stack(alignment: Alignment.centerLeft, children: [
            TextField(
              key: const ValueKey('mac-desktop-keyboard'),
              controller: _direct ? _live : widget.draft,
              focusNode: _focus,
              autofocus: true,
              readOnly: _sending || (_direct && !widget.ready),
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              obscureText: widget.secure,
              enableInteractiveSelection: !widget.secure,
              keyboardType: widget.secure
                  ? TextInputType.visiblePassword
                  : TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              minLines: 1,
              maxLines: widget.secure
                  ? 1
                  : _direct
                      ? 2
                      : 3,
              style: TextStyle(
                  color: _colors.onSurface, fontSize: 16, height: 1.4),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: _colors.surfaceContainerLowest,
                hintText: _direct ? null : _t('Edit before sending', '编辑后整段发送'),
                hintStyle: TextStyle(color: _colors.onSurfaceVariant),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide.none),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              ),
            ),
            if (_direct && !widget.secure)
              IgnorePointer(
                  child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _live,
                          builder: (_, value, child) => value.text != _anchor
                              ? const SizedBox.shrink()
                              : Text(
                                  widget.ready && _needsFocusConfirm
                                      ? _t('Confirm focus', '确认焦点')
                                      : widget.ready
                                          ? _t('Typing on Mac', '直接输入到 Mac')
                                          : _t('Waiting', '等待画面'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: _colors.onSurfaceVariant,
                                      fontSize: 15,
                                      height: 1.4))))),
          ]),
        )),
        const SizedBox(width: 5),
        if (!_direct)
          _button(_sending ? '…' : _t('Send', '发送'), _submit,
              key: const ValueKey('send-mac-text')),
        if (_direct)
          Semantics(
              button: true,
              label: _t('Delete on Mac', '删除 Mac 上的文字'),
              child: GestureDetector(
                  key: const ValueKey('remote-backspace'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _key('backspace'),
                  onLongPressStart: (_) {
                    _key('backspace');
                    _repeat?.cancel();
                    _repeat = Timer.periodic(const Duration(milliseconds: 105),
                        (_) => _key('backspace', repeat: true));
                  },
                  onLongPressEnd: (_) => _repeat?.cancel(),
                  onLongPressCancel: () => _repeat?.cancel(),
                  child: SizedBox.square(
                      dimension: 46,
                      child: Icon(Icons.backspace_outlined,
                          color: _colors.onSurface, size: 21)))),
      ]),
      if (_direct) const SizedBox(height: 4),
      if (_direct)
        SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              _button('↩', () => _key('return')),
              _button('←', () => _key('left')),
              _button('→', () => _key('right')),
              _button(_t('Undo', '撤销'), () => _key('z', modifiers: ['cmd'])),
              _button(
                  _t('Select all', '全选'), () => _key('a', modifiers: ['cmd'])),
              _button('↑', () => _key('up')),
              _button('↓', () => _key('down')),
              for (final entry in const {
                'cmd': '⌘',
                'ctrl': '⌃',
                'alt': '⌥',
                'shift': '⇧'
              }.entries)
                _button(
                    entry.value,
                    () => setState(() {
                          if (!_modifiers.remove(entry.key)) {
                            _modifiers.add(entry.key);
                          }
                        }),
                    selected: _modifiers.contains(entry.key)),
              _button('Esc', () => _key('escape')),
              _button('Tab', () => _key('tab')),
              _button('Del', () => _key('delete')),
            ])),
    ]);
  }
}
