import 'dart:io';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';

class CameraDraftResult {
  const CameraDraftResult(this.attachment, this.photo, this.viewport);

  final Map<String, Object?> attachment;
  final FileImage photo;
  final Rect viewport;
}

class ChatCameraSheet extends StatefulWidget {
  const ChatCameraSheet({super.key});

  @override
  State<ChatCameraSheet> createState() => _ChatCameraSheetState();
}

class _ChatCameraSheetState extends State<ChatCameraSheet> {
  MethodChannel? _camera;
  FileImage? _photo;
  String? _error;
  bool _ready = false;
  bool _canFlip = false;
  bool _busy = false;

  String _label(String en, String zh) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  Future<void> _start() async {
    final camera = _camera;
    if (camera == null) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final canFlip = await camera.invokeMethod<bool>('start') ?? false;
      if (!mounted) return;
      setState(() {
        _ready = true;
        _canFlip = canFlip;
      });
    } on PlatformException {
      if (mounted) {
        setState(
            () => _error = _label('The camera could not start.', '相机无法启动。'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _run(String action) async {
    final camera = _camera;
    if (camera == null || _busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      switch (action) {
        case 'capture':
          final path = await camera.invokeMethod<String>('capture');
          if (!mounted || path == null) return;
          final photo = FileImage(File(path));
          await precacheImage(photo, context);
          if (!mounted) return;
          setState(() => _photo = photo);
          await _attach(camera);
        case 'retake':
          await camera.invokeMethod<void>('retake');
          if (mounted) setState(() => _photo = null);
        case 'use':
          await _attach(camera);
        case 'flip':
          await camera.invokeMethod<void>('flip');
      }
    } on PlatformException {
      if (mounted) {
        setState(() => _error = action == 'use' || _photo != null
            ? _label('Could not attach the photo. Try again.', '未能添加照片，请重试。')
            : _label('Camera operation failed. Try again.', '相机操作失败，请重试。'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _attach(MethodChannel camera) async {
    final attachment = await camera.invokeMapMethod<String, Object?>('use');
    if (attachment == null) throw PlatformException(code: 'attachment_missing');
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    final viewport = box != null && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : Rect.zero;
    final photo = _photo;
    Navigator.of(context).pop(
      photo == null ? attachment : CameraDraftResult(attachment, photo, viewport),
    );
  }

  @override
  Widget build(BuildContext context) {
    final photo = _photo;
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    return SizedBox(
      width: double.infinity,
      height: media.size.height * .68,
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: scheme.surfaceContainer),
            if (defaultTargetPlatform == TargetPlatform.android)
              AndroidView(
                viewType: 'moze/chat-camera',
                onPlatformViewCreated: (id) {
                  _camera =
                      MethodChannel('com.openmausbot.android/chat-camera/$id');
                  _start();
                },
              ),
            if (photo != null)
              Image(
                  image: photo, fit: BoxFit.cover, excludeFromSemantics: true),
            if (!_ready && _error == null)
              const Center(
                  child: SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )),
            Positioned(
              left: 10,
              right: 10,
              top: 10,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _overlayButton(
                    tooltip: _label('Close', '关闭'),
                    icon: Icons.close,
                    onPressed:
                        _busy && _ready ? null : () => Navigator.pop(context),
                  ),
                  if (_canFlip && photo == null)
                    _overlayButton(
                      tooltip: _label('Switch camera', '切换摄像头'),
                      icon: Icons.cameraswitch_outlined,
                      onPressed: _busy ? null : () => _run('flip'),
                    ),
                ],
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: .52)
                    ],
                  ),
                ),
                child: SafeArea(
                  top: false,
                  minimum: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_error case final error?)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 7),
                          child: Text(error,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white)),
                        ),
                      SizedBox(
                        height: 66,
                        child: Center(child: _controls(photo != null)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls(bool reviewing) {
    if (!_ready) {
      return _error == null
          ? const SizedBox.shrink()
          : FilledButton.tonal(
              onPressed: _busy ? null : _start,
              child: Text(_label('Try again', '重试')),
            );
    }
    if (reviewing) {
      if (_error == null) {
        return Semantics(
          label: _label('Attaching photo', '正在添加照片'),
          child: const SizedBox.square(
            dimension: 23,
            child:
                CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
          ),
        );
      }
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.black.withValues(alpha: .27),
            ),
            onPressed: _busy ? null : () => _run('retake'),
            child: Text(_label('Retake', '重拍')),
          ),
          const SizedBox(width: 12),
          FilledButton(
            onPressed: _busy ? null : () => _run('use'),
            child: Text(_label('Retry', '重试')),
          ),
        ],
      );
    }
    return IconButton(
      tooltip: _label('Take photo', '拍摄'),
      onPressed: _busy ? null : () => _run('capture'),
      padding: const EdgeInsets.all(3),
      icon: Container(
        width: 58,
        height: 58,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .15),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
        ),
        child: _busy
            ? const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(
                    color: Colors.white, strokeWidth: 2),
              )
            : const DecoratedBox(
                decoration:
                    BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                child: SizedBox.square(dimension: 44),
              ),
      ),
    );
  }

  Widget _overlayButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) =>
      IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          foregroundColor: Colors.white,
          backgroundColor: Colors.black.withValues(alpha: .30),
        ),
        icon: AppIcon(icon, size: 21),
      );
}
