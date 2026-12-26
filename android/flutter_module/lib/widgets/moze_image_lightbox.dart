import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';

String _imgText(BuildContext context, String en, String zh) {
  final lang = Localizations.maybeLocaleOf(context)?.languageCode ?? 'zh';
  return lang == 'en' ? en : zh;
}

/// Interactive image lightbox supporting pinch/wheel zoom and rectangular
/// region selection ("圈选局部提问") that returns a normalized crop box to
/// attach to a follow-up question.
class MozeImageCropLightbox extends StatefulWidget {
  const MozeImageCropLightbox({
    super.key,
    required this.imageUrl,
    this.alt,
    this.onAskRegion,
  });

  final String imageUrl;
  final String? alt;
  final void Function(Rect normalizedRect, String promptSnippet)? onAskRegion;

  @override
  State<MozeImageCropLightbox> createState() => _MozeImageCropLightboxState();
}

class _MozeImageCropLightboxState extends State<MozeImageCropLightbox> {
  bool _cropMode = false;
  Offset? _dragStart;
  Offset? _dragCurrent;
  Rect? _selection;

  Rect? _normalizedSelection(Size size) {
    final s = _selection;
    if (s == null || size.width <= 0 || size.height <= 0) return null;
    final left = (s.left / size.width).clamp(0.0, 1.0);
    final top = (s.top / size.height).clamp(0.0, 1.0);
    final right = (s.right / size.width).clamp(0.0, 1.0);
    final bottom = (s.bottom / size.height).clamp(0.0, 1.0);
    if ((right - left) < 0.02 || (bottom - top) < 0.02) return null;
    return Rect.fromLTRB(left, top, right, bottom);
  }

  void _confirmSelection(Size size) {
    final norm = _normalizedSelection(size);
    if (norm == null) return;
    final x1 = (norm.left * 100).round();
    final y1 = (norm.top * 100).round();
    final x2 = (norm.right * 100).round();
    final y2 = (norm.bottom * 100).round();
    final label = widget.alt?.trim().isNotEmpty == true
        ? widget.alt!.trim()
        : widget.imageUrl;
    final snippet = '[图片框选区域 x=$x1%..$x2%, y=$y1%..$y2% · $label] ';
    widget.onAskRegion?.call(norm, snippet);
    Navigator.of(context).pop(snippet);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black87,
        foregroundColor: Colors.white,
        title: Text(
          widget.alt?.trim().isNotEmpty == true
              ? widget.alt!.trim()
              : _imgText(context, 'Image preview', '图片预览'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (widget.onAskRegion != null)
            TextButton.icon(
              onPressed: () => setState(() {
                _cropMode = !_cropMode;
                if (!_cropMode) {
                  _dragStart = null;
                  _dragCurrent = null;
                  _selection = null;
                }
              }),
              icon: AppIcon(
                _cropMode ? Icons.close : Icons.crop_free,
                size: 18,
                color: _cropMode ? scheme.primary : Colors.white,
              ),
              label: Text(
                _cropMode
                    ? _imgText(context, 'Cancel region', '取消框选')
                    : _imgText(context, 'Ask region', '框选提问'),
                style: TextStyle(
                    color: _cropMode ? scheme.primary : Colors.white),
              ),
            ),
          IconButton(
            tooltip: _imgText(context, 'Copy link', '复制链接'),
            onPressed: () => Clipboard.setData(ClipboardData(text: widget.imageUrl)),
            icon: const AppIcon(Icons.copy_outlined, size: 18, color: Colors.white),
          ),
        ],
      ),
      body: LayoutBuilder(builder: (context, constraints) {
        final area = constraints.biggest;
        final valid = _normalizedSelection(area) != null;
        return Stack(
          fit: StackFit.expand,
          children: [
            InteractiveViewer(
              minScale: 0.8,
              maxScale: 4.5,
              panEnabled: !_cropMode,
              scaleEnabled: !_cropMode,
              child: Center(
                child: Image.network(
                  widget.imageUrl,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Text(
                    _imgText(context, 'Unable to load image', '图片加载失败'),
                    style: const TextStyle(color: Colors.white70),
                  ),
                ),
              ),
            ),
            if (_cropMode)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (d) => setState(() {
                  _dragStart = d.localPosition;
                  _dragCurrent = d.localPosition;
                  _selection = Rect.fromPoints(d.localPosition, d.localPosition);
                }),
                onPanUpdate: (d) => setState(() {
                  final start = _dragStart;
                  if (start == null) return;
                  _dragCurrent = d.localPosition;
                  _selection = Rect.fromPoints(start, _dragCurrent!);
                }),
                child: CustomPaint(
                  painter: _CropBoxPainter(selection: _selection, color: scheme.primary),
                  child: const SizedBox.expand(),
                ),
              ),
            if (_cropMode)
              Positioned(
                left: 16,
                right: 16,
                bottom: 20,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: valid ? () => _confirmSelection(area) : null,
                      icon: const AppIcon(Icons.question_answer_outlined, size: 18),
                      label: Text(
                        valid
                            ? _imgText(context, 'Ask about selected region', '就框选区域提问')
                            : _imgText(context, 'Drag to select a region', '拖动框选局部区域'),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      }),
    );
  }
}

class _CropBoxPainter extends CustomPainter {
  const _CropBoxPainter({required this.selection, required this.color});

  final Rect? selection;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = selection;
    if (s == null || s.width < 2 || s.height < 2) return;
    final fill = Paint()..color = color.withValues(alpha: 0.16);
    final border = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    canvas.drawRect(s, fill);
    canvas.drawRect(s, border);
  }

  @override
  bool shouldRepaint(_CropBoxPainter old) =>
      old.selection != selection || old.color != color;
}
