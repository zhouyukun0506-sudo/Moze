import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'widgets/mobile_file_line.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');
String _t(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

Future<void> pickDesktopFiles(
    BuildContext context, String id, String label) async {
  try {
    final picked = await _channel.invokeListMethod<Object?>('pickDesktopFiles');
    if (picked == null || picked.isEmpty) return;
    try {
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _UploadDialog(id, label, picked.cast<Map>()),
      );
    } finally {
      await _channel.invokeMethod<void>('cancelDesktopUpload');
    }
  } on PlatformException catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(
              error.message ?? _t(context, 'Cannot open files', '无法打开文件'))));
    }
  }
}

class _UploadDialog extends StatefulWidget {
  const _UploadDialog(this.id, this.label, this.files);
  final String id;
  final String label;
  final List<Map> files;
  @override
  State<_UploadDialog> createState() => _UploadDialogState();
}

class _UploadDialogState extends State<_UploadDialog> {
  final _saved = <String>[];
  int _bytes = 0;
  bool _busy = false;
  bool _cancel = false;
  bool _finished = false;
  String? _error;

  Future<void> _progress(String handle) async {
    try {
      final bytes = await _channel
          .invokeMethod<int>('desktopUploadProgress', {'handle': handle});
      if (mounted &&
          _busy &&
          _saved.length < widget.files.length &&
          widget.files[_saved.length]['handle'] == handle &&
          bytes != null &&
          bytes > _bytes) {
        setState(() => _bytes = bytes);
      }
    } on PlatformException {
      // The upload receipt, not this optional sample, determines success.
    }
  }

  Future<void> _start() async {
    if (_busy || _finished) return;
    setState(() => _busy = true);
    try {
      for (final file in widget.files) {
        if (_cancel || !mounted) break;
        final handle = file['handle'] as String;
        final timer = Timer.periodic(
            const Duration(milliseconds: 350), (_) => _progress(handle));
        try {
          final result = await _channel.invokeMapMethod<String, Object?>(
              'uploadDesktopFile', {'id': widget.id, 'handle': handle});
          if (!mounted) return;
          if (result?['name'] is! String) {
            throw PlatformException(code: 'missing_receipt');
          }
          setState(() {
            _saved.add(result!['name'] as String);
            _bytes = 0;
          });
        } finally {
          timer.cancel();
        }
      }
    } on PlatformException catch (error) {
      if (mounted && !_cancel) {
        _error = error.message ??
            _t(context, 'Check the connection and Mac version.',
                '请检查连接和 Mac 版本。');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _finished = true;
        });
      }
    }
  }

  String _size(int size) => size < 1024
      ? '$size B'
      : size < 1048576
          ? '${(size / 1024).toStringAsFixed(1)} KiB'
          : '${(size / 1048576).toStringAsFixed(1)} MiB';

  @override
  Widget build(BuildContext context) {
    String t(String en, String zh) => _t(context, en, zh);
    final count = widget.files.length;
    final index = _saved.length;
    final size = index < count ? widget.files[index]['size'] as int? : null;
    final done = index == count;
    return PopScope(
        canPop: !_busy,
        child: AlertDialog(
          scrollable: true,
          title: Text(done
              ? t('Upload complete', '上传完成')
              : _finished
                  ? (_cancel
                      ? t('Stopped', '已停止')
                      : t('Upload interrupted', '上传中断'))
                  : (_busy
                      ? t('Uploading', '正在上传')
                      : t('Upload to Mac', '上传到 Mac'))),
          content: SizedBox(
              width: 340,
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.label,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(t('Downloads/Moze · $index of $count saved',
                        '下载/Moze · 已保存 $index/$count')),
                    const SizedBox(height: 12),
                    // AlertDialog uses IntrinsicWidth. Bound both axes instead
                    // of asking a lazy sliver for its intrinsic height.
                    SizedBox(
                        height:
                            ((20 + MediaQuery.textScalerOf(context).scale(40)) *
                                    count)
                                .clamp(0.0,
                                    MediaQuery.sizeOf(context).height * .40),
                        child: ListView.builder(
                            primary: false,
                            itemCount: count,
                            itemBuilder: (_, i) {
                              final file = widget.files[i];
                              final name = i < index
                                  ? _saved[i]
                                  : file['name'] as String;
                              return Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 6),
                                child: Row(children: [
                                  if (i < index)
                                    Icon(Icons.check_circle_outline,
                                        size: 20,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                        semanticLabel: t('Saved', '已保存'))
                                  else
                                    MozeFileGlyph(name),
                                  const SizedBox(width: 8),
                                  Expanded(
                                      child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      MozeFileNameLine(name),
                                      MozeFileMetadata(
                                        size: file['size'] is int &&
                                                (file['size'] as int) >= 0
                                            ? _size(file['size'] as int)
                                            : '—',
                                        modified:
                                            (file['modified'] as num?)?.toInt(),
                                      ),
                                    ],
                                  )),
                                ]),
                              );
                            })),
                    if (_busy && !done) ...[
                      Text('${widget.files[index]['name']} · ${_size(_bytes)}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      LinearProgressIndicator(
                          value: size == null || size <= 0
                              ? null
                              : (_bytes / size).clamp(0.0, 1.0)),
                    ],
                    if (_error != null)
                      Text(_error!,
                          maxLines: 4, overflow: TextOverflow.ellipsis),
                    if (!_busy && !_finished)
                      Text(t('Same names get a number. Up to 1 GiB per file.',
                          '同名自动编号，单个文件上限 1 GiB。')),
                  ])),
          actions: [
            if (!_busy)
              TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(_finished ? t('Done', '完成') : t('Cancel', '取消'))),
            if (_busy)
              TextButton(
                  onPressed: _cancel
                      ? null
                      : () {
                          setState(() => _cancel = true);
                          unawaited(_channel
                              .invokeMethod<void>('cancelDesktopUpload'));
                        },
                  child: Text(
                      _cancel ? t('Stopping…', '正在停止…') : t('Stop', '停止'))),
            if (!_busy && !_finished)
              FilledButton(
                  key: const ValueKey('confirm-mac-upload'),
                  onPressed: _start,
                  child: Text(t('Upload ($count)', '上传 $count 个文件'))),
          ],
        ));
  }
}
