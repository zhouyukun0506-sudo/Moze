import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'app_icon.dart';
import 'package:xterm/xterm.dart';

import 'widgets/moze_product_components.dart';
import 'widgets/moze_product_motion.dart';
import 'moze_selectable_text.dart';
import 'core/moze_diagnostics_log.dart';

const _pty = MethodChannel('com.openmausbot.android/cli-tools');
const _maxTabs = 4;

/// One pool per engine's root Navigator. No PTY, input or scrollback is
/// serialized into preferences or rebuilt when a route comes back.
final _hosts = Expando<_TerminalHost>('Moze terminal tabs');

class _TerminalHost extends ChangeNotifier {
  final tabs = <_PtyTab>[];
  int serial = 0;
  _PtyTab? current;
  double fontSize = 13;
  ThemeMode mode = ThemeMode.system;

  void changed() => notifyListeners();

  _PtyTab? open(String? cwd, String? preview) {
    if (tabs.length >= _maxTabs) return null;
    final tab = _PtyTab(this, ++serial, cwd);
    tabs.add(tab);
    current = tab;
    unawaited(tab.start(preview));
    return tab;
  }

  void remove(_PtyTab tab) {
    final index = tabs.indexOf(tab);
    if (index < 0) return;
    tabs.removeAt(index);
    if (current == tab) {
      current = tabs.isEmpty ? null : tabs[index.clamp(0, tabs.length - 1)];
    }
    tab.close();
    changed();
  }

  void endAll() {
    for (final tab in tabs) {
      tab.close();
    }
    tabs.clear();
    current = null;
  }
}

class _PtyTab {
  _PtyTab(this.owner, this.number, this.cwd) {
    // OSC 7 is a display hint only. It must never select a workspace, feed
    // shell input, change a launch path, or become an actionable URI.
    terminal.onPrivateOSC = (code, args) {
      if (code != '7' || args.length != 1 || args.single.length > 1024) return;
      final uri = Uri.tryParse(args.single);
      if (uri == null ||
          uri.scheme != 'file' ||
          uri.hasQuery ||
          uri.hasFragment ||
          uri.authority.isNotEmpty && uri.authority != 'localhost') {
        return;
      }
      try {
        final path = uri.toFilePath(windows: false);
        if (!path.startsWith('/') ||
            RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
                .hasMatch(path)) {
          return;
        }
        if (reportedPath != path) {
          reportedPath = path;
          owner.changed();
        }
      } on FormatException {
        return;
      } on UnsupportedError {
        return;
      }
    };
    terminal.onResize = (x, y, _, __) {
      columns = x;
      rows = y;
      send({'columns': x, 'rows': y});
    };
    terminal.onOutput = (text) {
      if (!responding && owner.current != this) return;
      if (text.isEmpty) return;
      if (!responding) {
        if (preview != null && RegExp(r'[\r\n\x03]').hasMatch(text)) {
          preview = null;
          owner.changed();
        }
        if (ctrl || alt) {
          if (ctrl && text.length == 1) {
            final code = text.toUpperCase().codeUnitAt(0);
            if (code >= 64 && code <= 95) text = String.fromCharCode(code - 64);
          }
          if (alt) text = '\x1b$text';
          ctrl = alt = false;
          owner.changed();
        }
      }
      send({'data': utf8.encode(text)});
    };
  }

  final _TerminalHost owner;
  final int number;
  final String? cwd;
  final terminal = Terminal(maxLines: 5000);
  final controller = TerminalController();
  final focus = FocusNode();
  final view = GlobalKey<TerminalViewState>();
  final header = GlobalKey();
  String? reportedPath;
  int columns = 48, rows = 24;
  String? id, name, preview, error;
  bool closed = false, starting = false, responding = false;
  bool ctrl = false, alt = false;
  bool reconnecting = false;
  Completer<void>? _reader;
  bool get waitingForResume => _reader != null;
  bool get live => id != null && !closed && !reconnecting;

  void resumeReader() {
    final reader = _reader;
    if (reader == null || reader.isCompleted) return;
    _reader = null;
    reader.complete();
  }

  void send(Map<String, Object?> data) {
    final session = id;
    if (closed || session == null || reconnecting) return;
    unawaited(_pty.invokeMethod<void>(
        'ptyInput', {'id': session, ...data}).catchError((Object e) {
      if (!closed && session == id) {
        error = e is PlatformException ? e.code : 'pty_input';
        owner.changed();
      }
    }));
  }

  Future<void> _stop(String session) async {
    try {
      await _pty.invokeMethod<void>('ptyStop', {'id': session});
    } on PlatformException catch (e, st) {
          // The channel host may itself already be tearing down.
          mozeLog.warn('interactive_terminal', 'caught exception in interactive_terminal._stop', e, st);
        } on MissingPluginException catch (e, st) {
          mozeLog.warn('interactive_terminal', 'caught exception in interactive_terminal._stop', e, st);
        }
  }

  // The engine and PTY stay alive on route changes. Retry only the pending
  // output ordinal; never repeat a keystroke, preview, command or ptyStart.
  // Keep this stream alive so UTF-8 and terminal parser state survive.
  Stream<List<int>> _read(String session) async* {
    var sequence = 0, attempts = 0;
    while (session == id && !closed) {
      Uint8List? bytes;
      try {
        if (reconnecting) {
          final active =
              await _pty.invokeMethod<bool>('ptyResume', {'id': session});
          if (closed || session != id) break;
          if (active != true) throw PlatformException(code: 'pty_closed');
          // An idle PTY can wait forever for output; restore interaction as
          // soon as the native host confirms the same session still exists.
          reconnecting = false;
          owner.changed();
        }
        bytes = await _pty.invokeMethod<Uint8List>(
            'ptyRead', {'id': session, 'sequence': sequence});
      } on PlatformException catch (failure) {
        if (closed || session != id) break;
        if (!const {
          'cli_failed',
          'channel-error',
          'terminal_busy',
          'pty_interrupted',
          'pty_read'
        }.contains(failure.code)) {
          rethrow;
        }
        reconnecting = true;
        ctrl = alt = false;
        if (++attempts <= 3) {
          owner.changed();
          await Future<void>.delayed(
              Duration(milliseconds: 160 << (attempts - 1)));
        } else {
          final waiting = _reader = Completer<void>();
          owner.changed();
          await waiting.future;
          attempts = 0;
        }
        continue;
      }
      if (bytes == null || bytes.isEmpty || closed || session != id) break;
      sequence++;
      attempts = 0;
      yield bytes;
    }
  }

  Future<void> start([String? suggestion]) async {
    if (closed || starting || id != null) return;
    starting = true;
    error = preview = reportedPath = null;
    ctrl = alt = false;
    owner.changed();
    String? opened;
    try {
      opened = await _pty.invokeMethod<String>(
          'ptyStart', {'cwd': cwd ?? '', 'columns': columns, 'rows': rows});
      if (opened == null || opened.isEmpty) throw StateError('pty_start');
      if (closed) {
        await _stop(opened);
        return;
      }
      if (owner.tabs.any((other) => other.id == opened)) {
        throw StateError('pty_duplicate');
      }
      id = opened;
      starting = false;
      send({'columns': columns, 'rows': rows});
      if (suggestion != null &&
          suggestion.isNotEmpty &&
          suggestion.length <= 4096 &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(suggestion)) {
        // A pending start may complete *after* a tab change. Never send the
        // preview to a different tab and never append a newline.
        preview = suggestion;
        send({'data': utf8.encode(suggestion)});
      }
      owner.changed();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (live &&
            owner.current == this &&
            view.currentContext != null &&
            ModalRoute.of(view.currentContext!)?.isCurrent == true) {
          view.currentState?.requestKeyboard();
        }
      });
      await for (final text
          in _read(opened).transform(const Utf8Decoder(allowMalformed: true))) {
        if (closed || opened != id) break;
        // xterm can automatically answer a device query on a background tab.
        responding = true;
        try {
          terminal.write(text);
        } finally {
          responding = false;
        }
      }
    } catch (e) {
      if (!closed) error = e is PlatformException ? e.code : 'pty_error';
    } finally {
      if (!closed) {
        final session = id;
        id = null;
        reconnecting = false;
        starting = false;
        ctrl = alt = false;
        if (session != null) await _stop(session);
        if (!closed) owner.changed();
      }
    }
  }

  void close() {
    if (closed) return;
    closed = true;
    resumeReader();
    final session = id;
    id = null;
    if (session != null) unawaited(_stop(session));
    terminal.onPrivateOSC = null;
    terminal.onOutput = null;
    terminal.onResize = null;
    // The old TerminalView may still be mounted until the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      focus.dispose();
      controller.dispose();
    });
  }
}

class InteractiveTerminal extends StatefulWidget {
  const InteractiveTerminal({super.key, this.cwd, this.suggestion});
  final String? cwd;
  final String? suggestion;

  static int countOf(BuildContext context) =>
      _hosts[Navigator.of(context, rootNavigator: true)]?.tabs.length ?? 0;

  @override
  State<InteractiveTerminal> createState() => _InteractiveTerminalState();
}

class _InteractiveTerminalState extends State<InteractiveTerminal> {
  late final _TerminalHost _host;
  bool _attached = false, _popped = false, _dialog = false;
  int _focusEpoch = 0;

  String t(String en, String zh) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;
  String _title(_PtyTab tab) =>
      tab.name ?? t('Shell ${tab.number}', '终端 ${tab.number}');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A new route recreates its tab strip at offset zero. A compact layout
    // can also remove the strip while a later tab stays alive. Reveal that
    // same session after layout, without reopening it or stealing IME focus.
    MediaQuery.sizeOf(context);
    MediaQuery.viewInsetsOf(context);
    if (_attached) {
      _reveal();
      return;
    }
    _attached = true;
    final root = Navigator.of(context, rootNavigator: true);
    _host = _hosts[root] ??= _TerminalHost();
    _host.addListener(_changed);
    if (_host.current != null) _reveal();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _popped) return;
      if (_host.tabs.isEmpty || widget.suggestion?.isNotEmpty == true) {
        _open(widget.suggestion);
      }
    });
  }

  void _changed() {
    if (mounted && !_popped) setState(() {});
  }

  void _notice(String message) {
    if (mounted) showMozeNotice(context, message);
  }

  void _open([String? suggestion]) {
    if (_host.tabs.length >= _maxTabs) {
      _notice(
          t('Four tabs open. Close one to start another.', '最多四个终端。请关闭一个再新建。'));
      return;
    }
    _unfocus();
    _host.open(widget.cwd, suggestion);
    _reveal(animate: true);
  }

  bool _revealScheduled = false;
  bool _animateReveal = false;

  void _reveal({bool animate = false}) {
    _animateReveal |= animate;
    if (_revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      final transition = _animateReveal;
      _animateReveal = false;
      if (!mounted || _popped) return;
      final header = _host.current?.header.currentContext;
      if (header == null) return;
      // Keep one active view: cross-fading a TerminalView duplicates focus,
      // keyboard and selection handlers. Only move the strip, never the PTY.
      final scroll = Scrollable.maybeOf(header, axis: Axis.horizontal);
      final box = header.findRenderObject();
      if (scroll == null || box is! RenderBox || !box.hasSize) return;
      unawaited(scroll.position.ensureVisible(
        box,
        alignment: .5,
        duration: transition && !MediaQuery.disableAnimationsOf(context)
            ? MozeMotion.release
            : Duration.zero,
        curve: Curves.easeOutCubic,
      ));
    });
  }

  void _unfocus() {
    _focusEpoch++;
    final tab = _host.current;
    if (tab == null) return;
    tab.focus.unfocus();
    tab.ctrl = tab.alt = false;
  }

  void _select(_PtyTab tab, {bool keepKeyboard = false}) {
    if (!mounted || _popped || tab.closed || tab == _host.current) return;
    final previous = _host.current;
    final focus =
        tab.live && (keepKeyboard || previous?.focus.hasFocus == true);
    if (focus) {
      // Transfer directly: un-focusing first would dismiss the Android IME.
      // _PtyTab routes events by identity even as the old view is removed.
      _focusEpoch++;
      if (previous != null) previous.ctrl = previous.alt = false;
      tab.focus.requestFocus();
    } else {
      _unfocus();
    }
    _host.current = tab;
    _host.changed();
    _reveal(animate: true);
    if (focus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_popped && tab == _host.current && tab.live) {
          tab.view.currentState?.requestKeyboard();
        }
      });
    }
  }

  Future<void> _rename(_PtyTab tab) async {
    if (_dialog) return;
    _dialog = true;
    var name = _title(tab);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(t('Rename tab', '重命名终端')),
        content: TextFormField(
          initialValue: name,
          autofocus: true,
          maxLength: 32,
          onChanged: (v) => name = v,
          onFieldSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('Cancel', '取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, name),
              child: Text(t('Save', '保存'))),
        ],
      ),
    );
    _dialog = false;
    if (!mounted || tab.closed || result == null) return;
    final clean = result
        .replaceAll(RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]'), '')
        .trim();
    tab.name = clean.isEmpty ? null : clean;
    _host.changed();
  }

  Future<void> _end(_PtyTab tab) async {
    if (_dialog || tab.closed) return;
    _dialog = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(t('End this session?', '结束终端会话？')),
        content: Text(t(
            '${_title(tab)}: This stops the shell and may interrupt an install.',
            '${_title(tab)}：关闭会结束 shell，可能中断安装。')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('Keep open', '继续使用'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(t('End session', '结束会话'))),
        ],
      ),
    );
    _dialog = false;
    if (!mounted || _popped || ok != true || tab.closed) return;
    _focusEpoch++;
    _host.remove(tab);
    _reveal();
    if (_host.tabs.isEmpty && Navigator.canPop(context)) Navigator.pop(context);
  }

  Future<void> _paste(_PtyTab tab) async {
    final epoch = _focusEpoch;
    bool active() =>
        mounted &&
        !_popped &&
        epoch == _focusEpoch &&
        _host.current == tab &&
        tab.live &&
        ModalRoute.of(context)?.isCurrent == true;
    final value = (await Clipboard.getData('text/plain'))?.text;
    if (!mounted || !active() || value == null) return;
    if (utf8.encode(value).length > 131072) {
      _notice(t('Paste at most 128 KiB at a time.', '每次最多粘贴 128 KiB。'));
      return;
    }
    if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
      final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                  scrollable: true,
                  title: Text(t('Paste control characters?', '粘贴内容含换行或控制字符')),
                  content: Text(t('This may execute commands immediately.',
                      '粘贴后可能立即执行命令。')),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: Text(t('Cancel', '取消'))),
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(t('Paste', '粘贴')))
                  ]));
      if (!active() || ok != true) return;
    }
    tab.ctrl = tab.alt = false;
    tab.terminal.paste(value);
    tab.focus.requestFocus();
    _host.changed();
  }

  void _copy(_PtyTab tab) {
    final selection = tab.controller.selection;
    if (selection == null) {
      _notice(t('Long-press to select text first.', '先长按选择文字。'));
      return;
    }
    Clipboard.setData(
        ClipboardData(text: tab.terminal.buffer.getText(selection)));
    tab.controller.clearSelection();
  }

  @override
  void dispose() {
    _host.removeListener(_changed);
    // A normal pop keeps the native handle; tearing down the host does not.
    if (!_popped) _host.endAll();
    super.dispose();
  }

  void _menu(_PtyTab tab, String action) {
    if (tab.closed || _popped || _host.current != tab) return;
    if (action.startsWith('switch:')) {
      final target = _host.tabs
          .where((entry) => 'switch:${entry.number}' == action)
          .firstOrNull;
      if (target != null) {
        _select(target,
            keepKeyboard: MediaQuery.viewInsetsOf(context).bottom > 0);
      }
      return;
    }
    switch (action) {
      case 'resume':
        tab.resumeReader();
      case 'rename':
        unawaited(_rename(tab));
      case 'copy':
        _copy(tab);
      case 'paste':
        unawaited(_paste(tab));
      case 'end':
        unawaited(_end(tab));
      case 'smaller':
        _host.fontSize = (_host.fontSize - 1).clamp(10, 26);
      case 'larger':
        _host.fontSize = (_host.fontSize + 1).clamp(10, 26);
      case 'system':
      case 'light':
      case 'dark':
        _host.mode = ThemeMode.values.byName(action);
      case 'path':
        showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
                  title: Text(tab.reportedPath == null
                      ? t('Starting directory', '启动目录')
                      : t('Last shell report', '终端上次报告的目录')),
                  content: SingleChildScrollView(
                      child: MozeSelectableText(
                          '${tab.reportedPath ?? tab.cwd ?? t("Active workspace at launch", "启动时的工作区")}\n\n${t("Run pwd in the shell to see its current directory.", "在 shell 输入 pwd 查看当前目录。")}')),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: Text(t('Close', '关闭')))
                  ],
                ));
    }
    _host.changed();
  }

  Widget _menuButton(_PtyTab tab) {
    PopupMenuItem<String> item(String action, String label,
            {bool enabled = true}) =>
        PopupMenuItem(value: action, enabled: enabled, child: Text(label));
    return PopupMenuButton<String>(
      key: const ValueKey('pty-options'),
      tooltip: t('Terminal options', '终端选项'),
      requestFocus: false,
      onSelected: (value) => _menu(tab, value),
      itemBuilder: (context) => [
        if (_host.tabs.length > 1) ...[
          for (final target in _host.tabs)
            CheckedPopupMenuItem<String>(
              key: ValueKey('pty-switch-${target.number}'),
              checked: target == tab,
              value: 'switch:${target.number}',
              child: Text('#${target.number}  ${_title(target)}',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          const PopupMenuDivider(),
        ],
        if (tab.waitingForResume) item('resume', t('Resume output', '恢复输出')),
        item('rename', t('Rename tab', '重命名终端')),
        item('copy', t('Copy selection', '复制选中内容')),
        item('paste', t('Paste', '粘贴'), enabled: tab.live),
        item(
            'path',
            tab.reportedPath == null
                ? t('Starting directory', '启动目录')
                : t('Last shell report', '终端上次报告的目录')),
        const PopupMenuDivider(),
        item('smaller',
            'A−   ${t("Smaller", "减小字号")}  ·  ${_host.fontSize.round()}',
            enabled: _host.fontSize > 10),
        item('larger', 'A+   ${t("Larger", "增大字号")}',
            enabled: _host.fontSize < 26),
        for (final pair in [
          (ThemeMode.system, t('Follow app', '跟随应用')),
          (ThemeMode.light, t('Light', '浅色')),
          (ThemeMode.dark, t('Dark', '深色'))
        ])
          CheckedPopupMenuItem(
              checked: _host.mode == pair.$1,
              value: pair.$1.name,
              child: Text(pair.$2)),
        const PopupMenuDivider(),
        item('end', t('End session', '结束会话')),
      ],
    );
  }

  Widget _tabs(_PtyTab tab) {
    final theme = Theme.of(context);
    return Row(children: [
      Expanded(
          child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final entry in _host.tabs)
            Semantics(
              key: entry.header,
              selected: tab == entry,
              button: true,
              child: InkWell(
                key: ValueKey('pty-tab-${entry.number}'),
                customBorder: AppShape.md,
                onTap: () => _select(entry),
                onLongPress: () => _rename(entry),
                child: AnimatedContainer(
                  // The tab stays a full 48dp target; only the tint insets.
                  margin:
                      const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : MozeMotion.release,
                  curve: Curves.easeOutCubic,
                  decoration: ShapeDecoration(
                    shape: AppShape.md,
                    color: tab == entry
                        ? Color.alphaBlend(
                            theme.colorScheme.primary.withValues(alpha: .11),
                            SurfaceLevel.card.colorOf(theme.colorScheme))
                        : Colors.transparent,
                  ),
                  child: Container(
                    constraints: BoxConstraints(
                        minHeight: 40,
                        maxWidth: ((MediaQuery.sizeOf(context).width - 104) / 2)
                            .clamp(80, 174)),
                    alignment: Alignment.center,
                    padding:
                        const EdgeInsets.symmetric(horizontal: MozeStyle.inset),
                    child: Text(
                        '${entry.live || entry.starting ? "" : "○ "}${_title(entry)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                            fontWeight: tab == entry
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: tab == entry
                                ? MozeStyle.color(context, MozeTone.active)
                                : theme.colorScheme.onSurfaceVariant)),
                  ),
                ),
              ),
            ),
        ]),
      )),
      IconButton(
          key: const ValueKey('pty-add'),
          tooltip: t('New tab', '新建终端'),
          onPressed: _host.tabs.length >= _maxTabs ? null : () => _open(),
          icon: const AppIcon(Icons.add)),
      IconButton(
          key: const ValueKey('pty-close'),
          tooltip: t('End session', '结束会话'),
          onPressed: () => _end(tab),
          icon: const AppIcon(Icons.close)),
    ]);
  }

  Widget _bar(_PtyTab tab) {
    const keys = <String, TerminalKey>{
      'Esc': TerminalKey.escape,
      'Tab': TerminalKey.tab,
      '↑': TerminalKey.arrowUp,
      '↓': TerminalKey.arrowDown,
      '←': TerminalKey.arrowLeft,
      '→': TerminalKey.arrowRight,
      '⌫': TerminalKey.backspace,
    };
    final scheme = Theme.of(context).colorScheme;
    final active = MozeStyle.color(context, MozeTone.active);
    Widget keyButton(String label, VoidCallback run, {bool pressed = false}) =>
        TextButton(
          key: ValueKey('pty-key-$label'),
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.standard,
            textStyle: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 13,
              fontWeight: FontWeight.w500,
              height: 1.3,
            ),
            foregroundColor: pressed
                ? scheme.onPrimary
                : label == 'Enter' ? active : scheme.onSurface,
            backgroundColor: pressed ? scheme.primary : null,
            shape: AppShape.md,
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 4),
          ),
          onPressed: () {
            if (tab != _host.current || !tab.live || _popped) return;
            if (label == 'Ctrl' || label == 'Alt') {
              unawaited(HapticFeedback.selectionClick());
            }
            run();
            tab.focus.requestFocus();
          },
          // The inset key face is independent of the full 48dp touch box.
          child: DecoratedBox(
            decoration: ShapeDecoration(
              shape: AppShape.sm,
              color: pressed
                  ? Colors.transparent
                  : label == 'Enter'
                      ? scheme.primary.withValues(alpha: .10)
                      : scheme.onSurface.withValues(alpha: .055),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 34, minHeight: 30),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Text(label, style: TextStyle(
                    fontWeight: label == 'Enter' ? FontWeight.w600 : null)),
                ),
              ),
            ),
          ),
        );
    return Row(children: [
      Expanded(
          child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          keyButton('Ctrl+C', () {
            tab.ctrl = tab.alt = false;
            tab.terminal.textInput('\x03');
            _host.changed();
          }),
          keyButton('Ctrl', () {
            tab.ctrl = !tab.ctrl;
            _host.changed();
          }, pressed: tab.ctrl),
          keyButton('Alt', () {
            tab.alt = !tab.alt;
            _host.changed();
          }, pressed: tab.alt),
          for (final pair in keys.entries)
            keyButton(pair.key, () => tab.terminal.keyInput(pair.value)),
          for (final k in ['R', 'D', 'L', 'A', 'E', 'Z'])
            keyButton(
                'Ctrl+$k',
                () => tab.terminal
                    .textInput(String.fromCharCode(k.codeUnitAt(0) - 64))),
        ]),
      )),
      const SizedBox(
          height: 24, child: VerticalDivider(width: 8, thickness: 0)),
      keyButton('Enter', () => tab.terminal.keyInput(TerminalKey.enter)),
    ]);
  }

  // xterm 4 has no theme.copyWith. Only the unstyled canvas and default
  // foreground follow pure black. Cache by effective color to keep the renderer stable
  // while terminal output updates. Selection, search and all ANSI slots stay
  // identical to the installed palette, including explicit ANSI black.
  TerminalTheme? _oled;
  TerminalTheme _oledPalette(ColorScheme scheme) {
    const base = TerminalThemes.defaultTheme;
    final existing = _oled;
    if (existing != null &&
        existing.foreground == scheme.onSurface &&
        existing.background == scheme.surface) {
      return existing;
    }
    return _oled = TerminalTheme(
      background: scheme.surface,
      foreground: scheme.onSurface,
      cursor: base.cursor,
      selection: base.selection,
      black: base.black,
      white: base.white,
      red: base.red,
      green: base.green,
      yellow: base.yellow,
      blue: base.blue,
      magenta: base.magenta,
      cyan: base.cyan,
      brightBlack: base.brightBlack,
      brightRed: base.brightRed,
      brightGreen: base.brightGreen,
      brightYellow: base.brightYellow,
      brightBlue: base.brightBlue,
      brightMagenta: base.brightMagenta,
      brightCyan: base.brightCyan,
      brightWhite: base.brightWhite,
      searchHitBackground: base.searchHitBackground,
      searchHitBackgroundCurrent: base.searchHitBackgroundCurrent,
      searchHitForeground: base.searchHitForeground,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tab = _host.current;
    final dark = _host.mode == ThemeMode.dark ||
        (_host.mode == ThemeMode.system &&
            Theme.of(context).brightness == Brightness.dark);
    final scheme = Theme.of(context).colorScheme;
    final followBlack = dark &&
        _host.mode == ThemeMode.system &&
        scheme.surface.toARGB32() == 0xff000000;
    final colors = !dark
        ? _paper
        : followBlack
            ? _oledPalette(scheme)
            : TerminalThemes.defaultTheme;
    return PopScope<void>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _popped = true;
          _unfocus();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: Navigator.canPop(context) ? 4 : MozeStyle.gutter,
          title: Text(
            tab == null
                ? t('Terminal', '交互终端')
                : tab.name == null
                    ? _title(tab)
                    : '#${tab.number}  ${_title(tab)}',
            key: const ValueKey('pty-active-caption'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (tab != null) ...[
              if (MediaQuery.sizeOf(context).width > 370)
                IconButton(
                    tooltip: t('Copy selection', '复制选中内容'),
                    onPressed: () => _copy(tab),
                    icon: const AppIcon(Icons.copy_outlined)),
              IconButton(
                  tooltip: t('Paste', '粘贴'),
                  onPressed: tab.live ? () => _paste(tab) : null,
                  icon: const AppIcon(Icons.content_paste)),
              IconButton(
                  tooltip: t('Keyboard', '键盘'),
                  onPressed: tab.live
                      ? () => tab.view.currentState?.requestKeyboard()
                      : null,
                  icon: const AppIcon(Icons.keyboard_outlined)),
              _menuButton(tab),
            ],
          ],
        ),
        body: SafeArea(
          top: false,
          child: tab == null
              ? Center(
                  child: FilledButton(
                      onPressed: () => _open(),
                      child: Text(t('New tab', '新建终端'))))
              : LayoutBuilder(builder: (context, box) {
                  final compact = box.maxHeight < 225;
                  final tiny = box.maxHeight < 112;
                  return Column(children: [
                    if (!compact) _tabs(tab),
                    if (tab.starting) const LinearProgressIndicator(),
                    if (!tiny &&
                        (tab.preview != null ||
                            tab.error != null ||
                            !tab.live && !tab.starting))
                      ConstrainedBox(
                          constraints:
                              BoxConstraints(maxHeight: box.maxHeight * .3),
                          child: SingleChildScrollView(
                              child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                            child: Row(children: [
                              Expanded(
                                  child: Text(
                                tab.reconnecting
                                    ? t('Output paused. Your session is retained.',
                                        '输出中断，原会话已保留。')
                                    : tab.error == 'pty_busy'
                                        ? t('Input buffer full. Check the last input.',
                                            '输入队列已满，请核对最后一次输入。')
                                        : tab.error != null
                                            ? t('Terminal unavailable. Check the folder and runtime.',
                                                '终端异常，请检查目录和运行环境。')
                                            : !tab.live
                                                ? t('Session ended', '会话已结束')
                                                : t('Check the command before Enter. Packages can run scripts.',
                                                    '按 Enter 前请核对命令，软件包可能运行脚本。'),
                                style: MozeStyle.metadata(context).copyWith(
                                    color: MozeStyle.color(
                                        context,
                                        tab.error != null
                                            ? MozeTone.error
                                            : MozeTone.attention)),
                              )),
                              if (tab.waitingForResume)
                                TextButton(
                                    key: const ValueKey('pty-resume'),
                                    onPressed: tab.resumeReader,
                                    child: Text(t('Resume', '恢复输出'))),
                              if (!tab.live &&
                                  !tab.starting &&
                                  !tab.reconnecting)
                                TextButton(
                                    onPressed: () => tab.start(),
                                    child: Text(t('Restart', '重开'))),
                              if (tab.error != null && tab.live)
                                IconButton(
                                    onPressed: () {
                                      tab.error = null;
                                      _host.changed();
                                    },
                                    icon: const AppIcon(Icons.close)),
                            ]),
                          ))),
                    Expanded(
                        child: ColoredBox(
                            color: colors.background,
                            child: TerminalView(
                              tab.terminal, key: tab.view,
                              controller: tab.controller,
                              focusNode: tab.focus, theme: colors,
                              keyboardAppearance:
                                  dark ? Brightness.dark : Brightness.light,
                              deleteDetection: true,
                              textStyle: TerminalStyle(
                                  fontFamily: 'monospace',
                                  fontSize: _host.fontSize,
                                  height: 1.32),
                              padding: const EdgeInsets.all(8),
                              readOnly: !tab.live,
                              keyboardType: TextInputType.text,
                              // Native keyboard paste must obey the same confirmation as touch.
                              onKeyEvent: (_, event) {
                                if (event.logicalKey ==
                                        LogicalKeyboardKey.keyV &&
                                    (HardwareKeyboard
                                            .instance.isControlPressed ||
                                        HardwareKeyboard
                                            .instance.isMetaPressed)) {
                                  if (event is KeyDownEvent && tab.live) {
                                    unawaited(_paste(tab));
                                  }
                                  return KeyEventResult.handled;
                                }
                                return KeyEventResult.ignored;
                              },
                            ))),
                    if (tab.live && !tiny)
                      Material(
                        color: SurfaceLevel.card
                            .colorOf(Theme.of(context).colorScheme),
                        child: DecoratedBox(
                          position: DecorationPosition.foreground,
                          decoration: BoxDecoration(
                            border: Border(
                                top: BorderSide(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withValues(alpha: .14),
                              width: 0,
                            )),
                          ),
                          child: _bar(tab),
                        ),
                      ),
                  ]);
                }),
        ),
      ),
    );
  }
}

// ANSI dark tones remain legible on paper. ANSI colors only affect terminal
// content; app controls keep the user's selected theme.
const _paper = TerminalTheme(
  cursor: Color(0x99324fa2),
  selection: Color(0x624d85d6),
  foreground: Color(0xff202536),
  background: Color(0xfffbfbfc),
  black: Color(0xff141922),
  white: Color(0xffd3dae4),
  red: Color(0xffae2026),
  green: Color(0xff196040),
  yellow: Color(0xff785300),
  blue: Color(0xff164cac),
  magenta: Color(0xff7e3084),
  cyan: Color(0xff125f76),
  brightBlack: Color(0xff535c6a),
  brightWhite: Color(0xffffffff),
  brightRed: Color(0xffb6192d),
  brightGreen: Color(0xff006137),
  brightYellow: Color(0xff825716),
  brightBlue: Color(0xff1c55bd),
  brightMagenta: Color(0xff973790),
  brightCyan: Color(0xff126b83),
  searchHitBackground: Color(0xffffdd8c),
  searchHitBackgroundCurrent: Color(0xffffb456),
  searchHitForeground: Color(0xff161a20),
);
