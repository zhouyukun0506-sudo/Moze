import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';

const _frontend = MethodChannel('com.openmausbot.android/frontend');

String _t(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

/// A bot page row (`kind:"app"`): the page the bot published, rendered in the
/// chat instead of falling back to its text. The document is the server's
/// sandboxed iframe `srcdoc`; the inline frame and the full-screen preview use
/// the same isolated origin, so the page never sees the app's own session.
class AppMessageCard extends StatefulWidget {
  const AppMessageCard({
    required this.messageId,
    required this.threadId,
    required this.app,
    required this.fallbackText,
    required this.onOpenExternal,
    super.key,
    this.inlinePreview = true,
  });

  final String messageId;
  final String threadId;
  final Map<String, Object?> app;
  final String fallbackText;
  /// Opens the same page full screen or in the virtual split.
  final Future<void> Function(String title, String html, bool split)
      onOpenExternal;
  /// Tests turn the platform WebView off; every other path stays identical.
  final bool inlinePreview;

  @override
  State<AppMessageCard> createState() => _AppMessageCardState();
}

class _AppMessageCardState extends State<AppMessageCard> {
  bool _loading = true;
  String? _error;
  String? _srcdoc;
  String? _blocked;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final blocked = '${widget.app['blocked'] ?? ''}'.trim();
    if (blocked.isNotEmpty) {
      setState(() {
        _loading = false;
        _blocked = blocked;
      });
      return;
    }
    try {
      final doc = await _frontend.invokeMapMethod<String, Object?>(
          'getChatAppDocument', {
        'threadId': widget.threadId,
        'messageId': widget.messageId,
        'rev': (widget.app['rev'] as num?)?.toInt() ?? 0,
      });
      if (!mounted) return;
      setState(() {
        _srcdoc = (doc?['srcdoc'] as String?)?.trim();
        _blocked = (doc?['blocked'] as Map?)?['reason']?.toString();
        _loading = false;
        _error = (_srcdoc?.isEmpty ?? true)
            ? _t(context, 'This page has no content to show.',
                '这个页面没有可显示的内容。')
            : null;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.message ??
            _t(context, 'This page could not be loaded.', '无法加载这个页面。');
      });
    } on MissingPluginException {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _t(context, 'This build cannot run bot pages.', '这个版本暂不支持机器人页面。');
      });
    }
  }

  Future<void> _open({required bool split}) async {
    final html = _srcdoc;
    if (html == null || html.isEmpty) {
      await widget.onOpenExternal('', '', split);
      return;
    }
    await widget.onOpenExternal(_title, html, split);
  }

  String get _title {
    final title = '${widget.app['title'] ?? ''}'.trim();
    return title.isEmpty ? _t(context, 'Bot page', '机器人页面') : title;
  }

  String get _summary {
    var text = widget.fallbackText.trim();
    if (text.toLowerCase().startsWith('[app]')) {
      text = text.substring(5).trim();
    }
    return text;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final height =
        ((widget.app['height'] as num?)?.toInt() ?? 320).clamp(160, 640);
    final preview = widget.inlinePreview && _srcdoc != null && _srcdoc!.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        key: ValueKey('app-card-${widget.messageId}'),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: const BorderRadius.all(Radius.circular(20)),
          border: widget.app['border'] == false
              ? null
              : Border.all(color: scheme.outlineVariant.withValues(alpha: .5)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
              child: Row(children: [
                AppIcon(Icons.widgets_outlined, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall),
                ),
                Text(
                    widget.app['source'] == 'mcp'
                        ? _t(context, 'App', '应用')
                        : _t(context, 'Interactive', '可交互'),
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant)),
              ]),
            ),
            if (_summary.isNotEmpty && !preview)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                child: Text(_summary,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall),
              ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 26),
                child: Center(
                    child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2))),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: Text(_error!,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.error)),
              ),
            if (_blocked != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: Text(
                    _t(context, 'This page is not available: ${_blocked!}',
                        '这个页面当前不可用：$_blocked'),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.error)),
              ),
            if (preview)
              SizedBox(
                height: height.toDouble(),
                child: defaultTargetPlatform == TargetPlatform.macOS
                    ? AppKitView(
                        viewType: 'moze/app-frame',
                        creationParams: {
                          'html': _srcdoc,
                          'height': height,
                        },
                        creationParamsCodec: const StandardMessageCodec(),
                      )
                    : defaultTargetPlatform == TargetPlatform.android
                        ? AndroidView(
                            viewType: 'moze/app-frame',
                            creationParams: {
                              'html': _srcdoc,
                              'height': height,
                            },
                            creationParamsCodec: const StandardMessageCodec(),
                          )
                        : const SizedBox.shrink(),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              child: Wrap(spacing: 4, runSpacing: 2, children: [
                TextButton.icon(
                  key: const ValueKey('app-open'),
                  onPressed: _srcdoc == null ? null : () => unawaited(_open(split: false)),
                  icon: const AppIcon(Icons.open_in_full, size: 16),
                  label: Text(_t(context, 'Open page', '打开页面')),
                ),
                TextButton.icon(
                  key: const ValueKey('app-split'),
                  onPressed: _srcdoc == null ? null : () => unawaited(_open(split: true)),
                  icon: const AppIcon(Icons.vertical_split_outlined, size: 16),
                  label: Text(_t(context, 'Open in split', '在分屏打开')),
                ),
                if (_srcdoc != null)
                  TextButton.icon(
                    key: const ValueKey('app-copy'),
                    onPressed: () {
                      unawaited(Clipboard.setData(ClipboardData(text: _srcdoc!)));
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                          content: Text(_t(context, 'Page HTML copied', '已复制页面 HTML')),
                          duration: const Duration(seconds: 2)));
                    },
                    icon: const AppIcon(Icons.copy, size: 16),
                    label: Text(_t(context, 'Copy HTML', '复制 HTML')),
                  ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}
