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
  late bool _direct;

  @override
  void initState() {
    super.initState();
    _direct = widget.secure || widget.draft.text.isEmpty;
    WidgetsBinding.instance.addObserver(this);
    _live.addListener(_edited);
  }

  @override
  void didUpdateWidget(RemoteKeyboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.ready) _repeat?.cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _repeat?.cancel();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _repeat?.cancel();
    _live.dispose();
    _focus.dispose();
    super.dispose();
  }

  int _deleting = 0;
  void _key(String name, {List<String>? modifiers, bool repeat = false}) {
    if (!widget.ready) return;
    final flags = modifiers ?? _modifiers.toList();
    if (repeat && _deleting >= 5) return;
    if (repeat) _deleting++;
    unawaited(widget.send({
      'type': 'key',
      'key': name,
      if (flags.isNotEmpty) 'modifiers': flags
    }).whenComplete(() {
      if (repeat) _deleting--;
    }));
  }

  void _edited() {
    if (_resetting || !_direct) return;
    final value = _live.value;
    final wasComposing = _composing;
    _composing = value.composing.isValid && !value.composing.isCollapsed;
    if (_composing) return;
    if (value == _empty) return;
    _resetting = true;
    _live.value = _empty;
    _resetting = false;
    if (!_focus.hasFocus || !widget.ready) return;
    if (value.text.isEmpty) {
      if (wasComposing) return;
      _key('backspace');
      return;
    }
    final text =
        value.text.startsWith(_anchor) ? value.text.substring(1) : value.text;
    if (text.isEmpty) return;
    if (text == '\n' || text == '\r') {
      _key('return');
    } else if (_modifiers.isNotEmpty &&
        RegExp(r'^[a-zA-Z0-9]$').hasMatch(text)) {
      _key(text.toLowerCase());
    } else if (widget.secure && text.length > 20) {
      _tooLong();
    } else if (utf8.encode(jsonEncode(text)).length <= 48000) {
      unawaited(widget.send({'type': 'text', 'text': text}));
    } else {
      widget.draft.text = text;
      setState(() => _direct = false);
      _tooLong();
    }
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
    if (_sending || !widget.ready || text.isEmpty) return;
    if (utf8.encode(jsonEncode(text)).length > 48000) {
      _tooLong();
      return;
    }
    setState(() => _sending = true);
    final ok = await widget.send({'type': 'paste', 'text': text});
    if (!mounted) return;
    if (ok && widget.draft.text == text) widget.draft.clear();
    setState(() {
      _sending = false;
      if (ok && widget.draft.text.isEmpty) _direct = true;
    });
    _focus.requestFocus();
  }

  Widget _button(String text, VoidCallback action,
          {bool selected = false, Key? key}) =>
      Padding(
          padding: const EdgeInsets.only(right: 5),
          child: TextButton(
            key: key,
            onPressed: action,
            style: TextButton.styleFrom(
                minimumSize: const Size(39, 36),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: selected
                    ? const Color(0xFFDAE7FF)
                    : const Color(0xFF232A36),
                foregroundColor:
                    selected ? const Color(0xFF112040) : Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9))),
            child: Text(text),
          ));

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        if (widget.secure)
          const Padding(
              padding: EdgeInsets.all(8),
              child: Icon(Icons.lock_outline, color: Colors.white70))
        else
          _button(_direct ? _t('Live', '实时') : _t('Draft', '草稿'), () {
            if (_sending) return;
            setState(() {
              _direct = !_direct;
              _modifiers.clear();
              _composing = false;
              _resetting = true;
              _live.value = _empty;
              _resetting = false;
            });
            _focus.requestFocus();
          }, selected: _direct, key: const ValueKey('remote-input-mode')),
        Expanded(
            child: Focus(
          onKeyEvent: (_, event) {
            if (!_direct ||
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
          child: TextField(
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
            style: const TextStyle(color: Colors.white, fontSize: 15),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: const Color(0xFF1F2530),
              hintText: _direct ? null : _t('Edit before sending', '编辑后整段发送'),
              hintStyle: const TextStyle(color: Colors.white54),
              suffixIcon: _direct
                  ? ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _live,
                      builder: (_, value, child) => value.text != _anchor
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.only(right: 10),
                              child: Text(
                                  widget.ready
                                      ? _t('Typing on Mac', '直接输入到 Mac')
                                      : _t('Waiting', '等待画面'),
                                  style: const TextStyle(
                                      color: Colors.white60, fontSize: 12))))
                  : null,
              suffixIconConstraints: const BoxConstraints(maxWidth: 122),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            ),
          ),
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
                  child: const SizedBox.square(
                      dimension: 46,
                      child: Icon(Icons.backspace_outlined,
                          color: Colors.white, size: 21)))),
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
