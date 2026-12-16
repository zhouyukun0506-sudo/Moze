part of '../main.dart';

/// The live row is the first child of a reversed sliver. Its leading offset
/// is always zero, so record its own height at layout time. Reading another
/// RenderBox.size during applyContentDimensions violates Flutter's contract.
class _MeasuredTail extends SingleChildRenderObjectWidget {
  const _MeasuredTail({required super.child, super.key});
  @override
  _TailBox createRenderObject(BuildContext context) => _TailBox();
}

class _TailBox extends RenderProxyBox {
  double extent = 0;
  @override
  void performLayout() {
    super.performLayout();
    extent = size.height;
  }
}

/// A reversed, variable-height sliver estimates its total extent. Using that
/// estimate to pin a reader causes jumps, especially with thousands of rows.
/// Compare the same mounted row across layouts. The live row measures its
/// own extent, and saved messages use their exact offset in sliver coordinates.
double? _rowAnchor(GlobalKey key) {
  final element = key.currentContext;
  if (element == null || !element.mounted) return null;
  return _anchorOffset(element.findRenderObject());
}

double? _anchorOffset(RenderObject? node) {
  if (node is _TailBox && node.attached) return node.extent;
  while (node is RenderBox && node.attached) {
    final data = node.parentData;
    if (data is SliverMultiBoxAdaptorParentData) {
      return data.layoutOffset;
    }
    node = node.parent;
  }
  return null;
}

class _TranscriptController extends ScrollController {
  _TranscriptController() : super(keepScrollOffset: false);
  ({RenderObject target, double end})? _anchor;

  void remember(GlobalKey key, {bool replaceLive = false}) {
    if (!hasClients ||
        (_anchor != null && !(replaceLive && _anchor?.target is _TailBox)))
      return;
    // Capture an active render object now, not a BuildContext that may have
    // been deactivated when the live row is replaced by a persisted message.
    final target = key.currentContext?.findRenderObject();
    final end = _anchorOffset(target);
    if (target != null && end != null) _anchor = (target: target, end: end);
  }

  void forgetAnchor() => _anchor = null;

  double _delta() {
    final anchor = _anchor;
    _anchor = null;
    if (anchor == null) return 0;
    final end = _anchorOffset(anchor.target);
    return end == null ? 0 : end - anchor.end;
  }

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics,
          ScrollContext context, ScrollPosition? oldPosition) =>
      _TranscriptPosition(
        physics: physics,
        context: context,
        oldPosition: oldPosition,
        keepScrollOffset: false,
        correction: _delta,
      );
}

class _TranscriptPosition extends ScrollPositionWithSingleContext {
  _TranscriptPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    required super.keepScrollOffset,
    required this.correction,
  });

  final double Function() correction;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final delta = correction();
    if (delta.abs() > .25 && hasPixels && pixels > minScrollExtent) {
      final next = (pixels + delta).clamp(minScrollExtent, maxScrollExtent);
      if ((next - pixels).abs() > .25) {
        // Layout-only adjustment before painting. Unlike jumpTo this preserves
        // an in-progress drag, wheel movement or ballistic scroll.
        correctPixels(next);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

class _TranscriptTitle extends StatelessWidget {
  const _TranscriptTitle({
    required this.name,
    required this.profile,
    required this.model,
    required this.onChooseModel,
  });

  final String name;
  final Map<String, Object?>? profile;
  final String? model;
  final VoidCallback? onChooseModel;

  static double height(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    return math.max(58, scale.scale(16) * 1.375 + scale.scale(12) * 1.5 + 14);
  }

  @override
  Widget build(BuildContext context) {
    final label = model;
    final canChoose = label != null && onChooseModel != null;
    final content = LayoutBuilder(builder: (context, constraints) {
      final largeText = MediaQuery.textScalerOf(context).scale(16) > 22;
      final avatar =
          profile != null && constraints.maxWidth >= (largeText ? 430 : 218);
      final modelText =
          (largeText && constraints.maxWidth < 330 && label != null)
              ? label.split(' · ').last
              : label;
      return Row(children: [
        if (avatar) ...[
          BotIdentity(bot: profile!, size: 32),
          const SizedBox(width: 10),
        ],
        Expanded(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MozeStyle.title(context)),
            if (label != null)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(
                    child: Text(modelText!,
                        semanticsLabel: label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MozeStyle.metadata(context))),
                if (canChoose && constraints.maxWidth > 42) ...[
                  const SizedBox(width: 2),
                  AppIcon(Icons.expand_more,
                      size: 15,
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ]
              ]),
          ],
        )),
      ]);
    });
    if (!canChoose) return content;
    return Tooltip(
      message: _text(context, 'Switch model: $label', '切换模型：$label'),
      child: InkWell(
        key: const ValueKey('chat-transcript-model'),
        onTap: onChooseModel,
        customBorder: AppShape.md,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: MozeStyle.touchTarget),
          child: content,
        ),
      ),
    );
  }
}

class _TranscriptAttachment extends StatelessWidget {
  const _TranscriptAttachment(
      {required this.attachment, required this.preview});
  final Map<String, Object?> attachment;
  final VoidCallback preview;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = '${attachment['name'] ?? _text(context, 'Attachment', '附件')}';
    final image = _isImageAttachment(attachment);
    return Semantics(
      button: true,
      label: _text(context, 'Preview $name', '预览 $name'),
      child: InkWell(
        onTap: preview,
        customBorder: AppShape.md,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, maxWidth: 320),
          child: image
              ? KeyedSubtree(
                  key: ValueKey(attachment['path'] ?? attachment['id']),
                  child: _ChatMessageImageThumb(attachment: attachment))
              : Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    AppIcon(Icons.description_outlined,
                        size: 20, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Flexible(
                        child: Text(name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium)),
                    const SizedBox(width: 4),
                    AppIcon(Icons.chevron_right,
                        size: 16, color: scheme.onSurfaceVariant),
                  ])),
        ),
      ),
    );
  }
}

/// Preview only through existing, scoped native methods. A path in a model
/// response never becomes a file-system read, URL opener or shell command.
Future<Object?> _loadTranscriptPreview(Map<String, Object?> attachment,
    {required bool Function() stillCurrent}) async {
  final path = '${attachment['path'] ?? ''}'.trim();
  if (path.isEmpty || path.contains('\u0000')) return null;
  try {
    if (_isImageAttachment(attachment)) {
      return await _native
          .invokeMethod<Uint8List>('getChatDraftThumbnail', {'path': path});
    }
    if (!RegExp(
            r'\.(?:txt|md|csv|json|log|xml|yaml|yml|dart|js|ts|py|kt|swift|html|css)$',
            caseSensitive: false)
        .hasMatch(path)) {
      return null;
    }
    final snapshot =
        await _native.invokeMapMethod<String, Object?>('getSurfaceSnapshot', {
      'surface': 'files',
    });
    if (!stillCurrent() ||
        !_maps(snapshot?['files']).any((f) => f['path'] == path)) {
      return null;
    }
    return await _native
        .invokeMethod<String>('readFilePreview', {'path': path});
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

class _TranscriptPreview extends StatelessWidget {
  const _TranscriptPreview({required this.attachment, required this.data});
  final Map<String, Object?> attachment;
  final Future<Object?> data;

  @override
  Widget build(BuildContext context) {
    final name = '${attachment['name'] ?? _text(context, 'Attachment', '附件')}';
    final unavailable = Center(
        child: Padding(
      padding: const EdgeInsets.all(20),
      child: Text(_text(context, 'Preview unavailable', '此附件暂不支持预览'),
          textAlign: TextAlign.center, style: MozeStyle.metadata(context)),
    ));
    return Dialog(
      insetPadding: const EdgeInsets.all(18),
      shape: AppShape.xl,
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxWidth: 680,
            maxHeight: math.max(144, MediaQuery.sizeOf(context).height * .72)),
        child: Column(children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 4, 4),
            child: Row(children: [
              Expanded(
                  child: Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MozeStyle.title(context))),
              const CloseButton(),
            ]),
          ),
          MozeStyle.divider(context),
          Expanded(
              child: FutureBuilder<Object?>(
            future: data,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final value = snapshot.data;
              if (value is Uint8List && value.isNotEmpty) {
                return InteractiveViewer(
                  minScale: 1,
                  maxScale: 4,
                  child: Center(
                      child: Image.memory(value,
                          fit: BoxFit.contain,
                          semanticLabel: name,
                          errorBuilder: (_, error, stack) => unavailable)),
                );
              }
              if (value is String && value.isNotEmpty) {
                return SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: SelectionArea(
                        child: Text(value,
                            style: Theme.of(context).textTheme.bodyMedium)));
              }
              return unavailable;
            },
          )),
        ]),
      ),
    );
  }
}
