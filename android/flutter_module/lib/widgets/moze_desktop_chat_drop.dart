import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../core/moze_diagnostics_log.dart';

/// Dart sends just the visible composer rectangle and a registration number.
/// File selection, confirmation and local upload stay on the AppKit side.
class MozeComposerDropTarget extends StatefulWidget {
  const MozeComposerDropTarget({
    required this.scope,
    required this.enabled,
    required this.isCurrent,
    required this.onFiles,
    required this.onFailure,
    required this.child,
    this.stageForPhone = false,
    super.key,
  });

  /// Opt-in: receive one locally staged file only, never an uploaded chat path.
  final bool stageForPhone;
  final Object scope;
  final bool enabled;
  final Future<bool> Function() isCurrent;
  final ValueChanged<List<Map<String, Object?>>> onFiles;
  final VoidCallback onFailure;
  final Widget child;

  @override
  State<MozeComposerDropTarget> createState() => _MozeComposerDropTargetState();
}

class _MozeComposerDropTargetState extends State<MozeComposerDropTarget> {
  static const _channel = MethodChannel('app.moze.macos/chat-attachment-drop');
  static int _serial = 0;
  static _MozeComposerDropTargetState? _owner;
  int? _token;
  Rect? _published;
  bool _queued = false;
  bool _hover = false;
  String? _pending;

  bool get _active =>
      mounted &&
      widget.enabled &&
      defaultTargetPlatform == TargetPlatform.macOS &&
      ModalRoute.isCurrentOf(context) == true &&
      TickerMode.valuesOf(context).enabled;

  Rect? _bounds() {
    final box = context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return null;
    }
    final rect = Rect.fromPoints(box.localToGlobal(Offset.zero),
        box.localToGlobal(box.size.bottomRight(Offset.zero)));
    if (!rect.isFinite || rect.isEmpty) return null;
    final screen = Offset.zero & MediaQuery.sizeOf(context);
    return rect.overlaps(screen) ? rect.intersect(screen) : null;
  }

  Future<void> _publish(String method, Map<String, Object> args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // Widget tests and older native runners still have the file picker.
    } on PlatformException {
      // Never retry with a path or a different workspace.
    }
  }

  void _disarm() {
    final token = _token;
    _published = null;
    _token = null;
    _pending = null;
    _hover = false;
    if (token != null && identical(_owner, this)) {
      _owner = null;
      _channel.setMethodCallHandler(null);
      unawaited(_publish('disarm', {'token': token}));
    }
  }

  void _queue() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!_active) {
        _disarm();
        return;
      }
      final bounds = _bounds();
      if (bounds == null) {
        _disarm();
        return;
      }
      if (!identical(_owner, this)) {
        _owner?._disarm();
        _owner = this;
        _channel.setMethodCallHandler(_event);
      }
      if (_published == bounds) return;
      _published = bounds;
      _token ??= ++_serial;
      unawaited(_publish('arm', {
        'token': _token!,
        if (widget.stageForPhone) 'stageForPhone': true,
        'x': bounds.left,
        'y': bounds.top,
        'width': bounds.width,
        'height': bounds.height,
      }));
    });
  }

  Future<bool> _event(MethodCall call) async {
    final args = call.arguments;
    if (args is! Map || args['token'] is! int) return false;
    final token = args['token'];
    bool matches() =>
        mounted && _token == token && identical(_owner, this) && _active;
    if (!matches()) return false;
    if (call.method == 'hover') {
      final hover = args['active'] == true;
      if (hover != _hover) setState(() => _hover = hover);
      return true;
    }
    final id = args['request'];
    if (id is! String || id.isEmpty) return false;
    if (call.method == 'cancel') {
      if (_pending == id) _pending = null;
      return true;
    }
    if (call.method == 'authorize') {
      if (_pending != null) return false;
      final x = args['x'], y = args['y'];
      if (x is! num || y is! num) return false;
      final point = Offset(x.toDouble(), y.toDouble());
      bool inside() => _bounds()?.contains(point) == true;
      if (!inside()) return false;
      _pending = id;
      try {
        if (await widget.isCurrent() &&
            matches() &&
            inside() &&
            _pending == id) {
          return true;
        }
      } catch (e, st) {
          // Unknown workspace, gone route, or bridge failure: refuse by default.
          mozeLog.warn('moze_desktop_chat_drop', 'caught exception in moze_desktop_chat_drop.inside', e, st);
        }
      if (_pending == id) _pending = null;
      return false;
    }
    if (_pending != id) return false;
    if (call.method == 'recheck') {
      try {
        return await widget.isCurrent() && matches() && _pending == id;
      } catch (_) {
        return false;
      }
    }
    if (call.method == 'failure') {
      _pending = null;
      widget.onFailure();
      return true;
    }
    if (call.method != 'deliver') return false;
    // Consume the ticket before the async workspace check to reject replays.
    _pending = null;
    final files = args['files'];
    try {
      if (files is! List || files.isEmpty || files.length > 8) {
        throw const FormatException();
      }
      final result = files.map((value) {
        final item = Map<String, Object?>.from(value as Map);
        if (widget.stageForPhone) {
          if (files.length != 1 ||
              item.length != 2 ||
              item['name'] is! String ||
              item['data'] is! String) {
            throw const FormatException();
          }
          return item;
        }
        if (!const ['image', 'file'].contains(item['kind']) ||
            item['path'] is! String ||
            (item['path'] as String).trim().isEmpty) {
          throw const FormatException();
        }
        return item;
      }).toList(growable: false);
      if (!await widget.isCurrent() || !matches()) return false;
      widget.onFiles(result);
      return true;
    } catch (_) {
      if (matches()) widget.onFailure();
      return false;
    }
  }

  @override
  void didUpdateWidget(MozeComposerDropTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scope != oldWidget.scope ||
        widget.stageForPhone != oldWidget.stageForPhone ||
        !widget.enabled) {
      _disarm();
    }
  }

  @override
  void dispose() {
    _disarm();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    MediaQuery.sizeOf(context);
    if (!_active) _disarm();
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _queue();
        return false;
      },
      child: LayoutBuilder(builder: (context, limits) {
        _queue();
        return SizeChangedLayoutNotifier(
          child: DecoratedBox(
            key: const ValueKey('mac-chat-file-drop'),
            position: DecorationPosition.foreground,
            decoration: ShapeDecoration(
              shape: AppShape.md.copyWith(
                side: _hover
                    ? BorderSide(
                        color: Theme.of(context).colorScheme.primary, width: 2)
                    : BorderSide.none,
              ),
            ),
            child: widget.child,
          ),
        );
      }),
    );
  }
}
