import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fl_clash/ui/shape.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, MissingPluginException, PlatformException;
import 'package:material_ui/material_ui.dart';

import '../chat_composer_layout.dart';
import '../app_icon.dart';
import '../core/moze_bridge.dart';
import 'moze_anchored_menu.dart';
import 'moze_primitives.dart';
import 'moze_product_motion.dart';
import 'phone_delivery_queue.dart';
import '../moze_selectable_text.dart';

final _identifier = RegExp(r'^[a-zA-Z0-9_-]{1,120}$');
final _photoId = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
final _unsafe = RegExp(r'[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]', unicode: true);

bool _validText(String text) =>
    text.length <= 8192 &&
    !text.contains('\x00') &&
    !text.toLowerCase().contains('<attached-') &&
    utf8.encode(text).length <= 8192 &&
    utf8.decode(utf8.encode(text)) == text;

String _label(Object? raw) => raw is String && raw.length <= 1024
    ? raw.replaceAll(_unsafe, ' ').trim()
    : '';

bool phoneShareLink(String raw) {
  if (!_validText(raw) ||
      raw.contains(_unsafe) ||
      raw.contains(RegExp(r'[\s\\]'))) {
    return false;
  }
  final uri = Uri.tryParse(raw);
  return uri != null &&
      uri.hasAuthority &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      (uri.scheme == 'http' || uri.scheme == 'https');
}

typedef PhoneMacTarget = ({String bot, String thread, String title});

/// Mac execution is a per-room, user-selected *local* conversation. It is not
/// granted phone history, credentials, or tools. No hidden model fallback.
class PhoneTransferController extends ChangeNotifier {
  PhoneMacTarget? _mac;
  bool _sending = false;
  bool _disposed = false;
  int _epoch = 0;
  final _outstanding = <(String, String, String), String>{};

  PhoneMacTarget? get target => _mac;
  bool get isMac => _mac != null;
  String? get targetTitle => _mac?.title;
  bool get busy => _sending;

  Future<List<PhoneMacTarget>> targets() async {
    final workspace = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('getActiveWorkspace')
        .timeout(const Duration(seconds: 5));
    if (workspace?['mode'] != 'local' ||
        workspace?['id'] != null ||
        _disposed) {
      throw const FormatException();
    }
    final data = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('getHomeSnapshot')
        .timeout(const Duration(seconds: 12));
    final rows = data?['threads'];
    if (data?['running'] != true || rows is! List || _disposed) {
      throw const FormatException();
    }
    final seen = <(String, String)>{};
    final result = <PhoneMacTarget>[];
    for (final row in rows) {
      if (row is! Map || row['archived'] == true) continue;
      final bot = row['botId'], thread = row['threadId'];
      if (bot is! String ||
          thread is! String ||
          !_identifier.hasMatch(bot) ||
          !_identifier.hasMatch(thread)) {
        continue;
      }
      if (!seen.add((bot, thread))) throw const FormatException();
      final owner = _label(row['botName']);
      final name = _label(row['title']);
      result.add((
        bot: bot,
        thread: thread,
        title: [owner.isEmpty ? bot : owner, name.isEmpty ? thread : name]
            .join(' · ')
      ));
    }
    return result;
  }

  void select(PhoneMacTarget target) {
    if (_disposed || _sending) return;
    _epoch++;
    _mac = target;
    notifyListeners();
  }

  void reset() {
    if (_disposed) return;
    _epoch++;
    _mac = null;
    notifyListeners();
  }

  Future<PhoneDeliveryState> sendOnMac(String text,
      {required bool Function() active}) async {
    final target = _mac;
    if (target == null ||
        _disposed ||
        _sending ||
        !active() ||
        text.trim().isEmpty ||
        !_validText(text)) {
      return PhoneDeliveryState.refused;
    }
    final epoch = _epoch;
    bool current() =>
        !_disposed && epoch == _epoch && _mac == target && active();
    _sending = true;
    notifyListeners();
    try {
      final live = await targets();
      if (!current() || !live.contains(target)) {
        return PhoneDeliveryState.refused;
      }
      final key = (target.bot, target.thread, text);
      if (!_outstanding.containsKey(key) && _outstanding.length >= 12) {
        return PhoneDeliveryState.refused;
      }
      final id = _outstanding.putIfAbsent(key, phoneDeliveryId);
      final reply = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('sendChatMessage', {
        'sendWorkspace': 'local',
        'botId': target.bot,
        'threadId': target.thread,
        'groupId': '',
        'sendId': id,
        'text': text,
      }).timeout(const Duration(seconds: 35));
      if (!current() ||
          reply == null ||
          reply['ok'] != true ||
          reply['error'] != null ||
          reply['threadId'] != target.thread ||
          (reply['sendId'] != null && reply['sendId'] != id) ||
          (reply['botId'] != null && reply['botId'] != target.bot)) {
        return PhoneDeliveryState.refused;
      }
      final message = reply['message'];
      if (message != null &&
          (message is! Map ||
              (message['sendId'] != null && message['sendId'] != id) ||
              (message['threadId'] != null &&
                  message['threadId'] != target.thread))) {
        return PhoneDeliveryState.refused;
      }
      final receipt = reply['queued'] == true
          ? reply['queueId']
          : message is Map
              ? message['id']
              : reply['messageId'];
      if (receipt is! String || !_identifier.hasMatch(receipt)) {
        return PhoneDeliveryState.refused;
      }
      _outstanding.remove(key);
      return PhoneDeliveryState.delivered;
    } catch (_) {
      // The receipt is uncertain. Never reroute this text to the phone.
      return PhoneDeliveryState.refused;
    } finally {
      _sending = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<List<String>> readOnMac({required bool Function() active}) async {
    final target = _mac;
    final epoch = _epoch;
    bool current() =>
        !_disposed && epoch == _epoch && target == _mac && active();
    if (target == null ||
        !current() ||
        !(await targets()).contains(target) ||
        !current()) {
      throw const FormatException();
    }
    final chat = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getChatSnapshot', {
      'botId': target.bot,
      'threadId': target.thread,
      'groupId': ''
    }).timeout(const Duration(seconds: 10));
    final rows = chat?['messages'];
    final threads = chat?['threads'];
    if (!current() ||
        chat?['botId'] != target.bot ||
        chat?['threadId'] != target.thread ||
        threads is! List ||
        !threads.any(
            (entry) => entry is Map && entry['threadId'] == target.thread) ||
        rows is! List) {
      throw const FormatException();
    }
    return rows.reversed
        .whereType<Map>()
        .where((r) =>
            r['role'] == 'assistant' &&
            r['card'] == null &&
            r['tool'] == null &&
            r['text'] is String &&
            (r['text'] as String).trim().isNotEmpty)
        .take(5)
        .map((r) => r['text'] as String)
        .toList(growable: false);
  }

  @override
  void dispose() {
    _disposed = true;
    _mac = null;
    _outstanding.clear();
    super.dispose();
  }
}

typedef PhoneTransferPhoto = ({String id, Uint8List bytes});
typedef _File = ({String name, String data, int size});

bool _relayImageName(String name) =>
    RegExp(r'\.(png|jpe?g|gif|webp)$', caseSensitive: false).hasMatch(name);

_File _pickedFile(Object? raw) {
  if (raw is! Map || raw.length != 2) throw const FormatException();
  final name = raw['name'], data = raw['data'];
  if (name is! String ||
      name.isEmpty ||
      name != name.trim() ||
      name.startsWith('.') ||
      name.length > 180 ||
      utf8.encode(name).length > 220 ||
      _unsafe.hasMatch(name) ||
      RegExp(r'[<>"/\\]').hasMatch(name) ||
      data is! String ||
      data.isEmpty ||
      data.length > 349528) {
    throw const FormatException();
  }
  final buffer = base64Decode(data);
  if (buffer.length > 262144 || base64Encode(buffer) != data) {
    throw const FormatException();
  }
  return (name: name, data: data, size: buffer.length);
}

// Require a small JPEG frame before a peer-supplied byte array reaches the
// decoder. No APP1, provider identifiers or original metadata are accepted.
bool _thumbnail(Uint8List b) {
  if (b.length < 12 ||
      b.length > 16384 ||
      b.first != 255 ||
      b[1] != 216 ||
      b[b.length - 2] != 255 ||
      b.last != 217) {
    return false;
  }
  var frame = false;
  int word(int pos) => b[pos] * 256 + b[pos + 1];
  for (int i = 2; i + 4 < b.length;) {
    if (b[i++] != 255) return false;
    final type = b[i++];
    if (type == 225 || type == 254) return false;
    final size = word(i);
    if (size < 2 || i + size > b.length - 2) return false;
    if (type == 192 || type == 194) {
      if (frame ||
          size < 8 ||
          word(i + 3) < 1 ||
          word(i + 3) > 168 ||
          word(i + 5) < 1 ||
          word(i + 5) > 168) {
        return false;
      }
      frame = true;
    }
    if (type == 218) return frame;
    i += size;
  }
  return false;
}

List<PhoneTransferPhoto> phoneTransferPhotos(Map<String, Object?> body) {
  final items = body['items'];
  if (body.length != 1 || items is! List || items.length > 6) {
    throw const FormatException();
  }
  final seen = <String>{};
  return items.map((row) {
    if (row is! Map || row.length != 2) throw const FormatException();
    final id = row['id'], data = row['data'];
    if (id is! String ||
        !_photoId.hasMatch(id) ||
        !seen.add(id) ||
        data is! String ||
        data.length > 21848) {
      throw const FormatException();
    }
    final image = base64Decode(data);
    if (!_thumbnail(image) || base64Encode(image) != data) {
      throw const FormatException();
    }
    return (id: id, bytes: image);
  }).toList(growable: false);
}

enum _Feed { selection, clipboard, file }

class PhoneTransferTools extends StatefulWidget {
  const PhoneTransferTools({
    super.key,
    required this.deviceId,
    required this.botId,
    required this.threadId,
    required this.controller,
    required this.active,
    required this.request,
    required this.onChanged,
    required this.transfer,
    this.enabled = true,
    this.engineInHeader = false,
    this.asMenu = false,
  });
  final String deviceId, botId, threadId;
  final TextEditingController controller;
  final bool Function() active;
  final PhoneDeliveryRequest request;
  final VoidCallback onChanged;
  final PhoneTransferController transfer;
  final bool enabled;
  final bool engineInHeader;
  final bool asMenu;
  @override
  State<PhoneTransferTools> createState() => PhoneTransferToolsState();
}

class PhoneTransferToolsState extends State<PhoneTransferTools> {
  bool _busy = false;
  int _epoch = 0;
  final _uncertain = <(String, String, String), String>{};
  String t(String en, String zh) => mozeT(context, en, zh);
  bool get _active => mounted && widget.active();
  bool get _ready => !_busy && widget.enabled && !widget.transfer.busy;
  bool get _composing =>
      widget.controller.value.composing.isValid &&
      !widget.controller.value.composing.isCollapsed;
  Map<String, Object?> get _room =>
      {'botId': widget.botId, 'threadId': widget.threadId};

  @override
  void didUpdateWidget(PhoneTransferTools oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deviceId != widget.deviceId ||
        oldWidget.botId != widget.botId ||
        oldWidget.threadId != widget.threadId ||
        oldWidget.transfer != widget.transfer) {
      _epoch++;
      _busy = false;
      _uncertain.clear();
    }
  }

  void _note(String message) {
    if (_active) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  // The header and composer share one grant/composition/busy gate and one
  // engine chooser; changing the button location must not fork its state.
  void chooseEngine() => unawaited(_run(_engine));
  void pickFile() => unawaited(_run((active) => _feed(_Feed.file, active)));

  /// Read a clipboard image/file for Cmd+V. Returns true when the clipboard
  /// held an attachment (or an invalid attachment was reported), so the caller
  /// must not also paste the same clipboard as plain text.
  Future<bool> pasteClipboard() async {
    if (!_active || !_ready || _composing) return false;
    var handled = false;
    await _run((active) async {
      final read = await _readClipboardFile(active);
      if (!active()) return;
      if (read.failed) {
        handled = true;
        return;
      }
      final file = read.file;
      if (file == null) return;
      handled = true;
      await _confirm(active,
          text: widget.controller.text, file: file, clear: true);
    });
    return handled;
  }

  Future<void> _run(
      Future<void> Function(bool Function() active) operation) async {
    if (!_active || !_ready || _composing) return;
    final token = ++_epoch;
    bool current() => _active && token == _epoch;
    setState(() => _busy = true);
    try {
      await operation(current);
    } catch (_) {
      if (current()) {
        _note(t('Unconfirmed. Check the destination before retrying.',
            '操作结果待确认，请核对目标会话后再重试。'));
      }
    } finally {
      if (mounted && token == _epoch) setState(() => _busy = false);
    }
  }

  Future<T?> _dialog<T>(String title, Widget child, {String? action}) {
    final token = _epoch;
    final close = t('Close', '关闭');
    return showDialog<T>(
      context: context,
      animationStyle: MozeMotion.style(context),
      builder: (ctx) => _LivePreview(
        current: () => _active && token == _epoch,
        child: AlertDialog(
          scrollable: true,
          title: Text(title),
          content: SizedBox(width: 380, child: child),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(close)),
            if (action != null)
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(action)),
          ],
        ),
      ),
    );
  }

  Future<void> _engine(bool Function() active) async {
    if (widget.transfer.isMac) {
      widget.transfer.reset();
      widget.onChanged();
      return;
    }
    final options = await widget.transfer.targets();
    if (!active()) return;
    if (options.isEmpty) {
      _note(t('Create a Mac conversation first.', '请先在 Mac 新建一个会话。'));
      return;
    }
    final target = await _dialog<PhoneMacTarget>(
        t('Use a Mac model', '借用 Mac 模型'), _MacTargets(options: options));
    if (target == null || !active() || !widget.enabled || _composing) return;
    widget.transfer.select(target);
    widget.onChanged();
  }

  Future<void> _results(bool Function() active) async {
    final rows = await widget.transfer.readOnMac(active: active);
    if (!active()) return;
    await _dialog<void>(
        'Mac · ${widget.transfer.targetTitle ?? ''}',
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (rows.isEmpty) Text(t('No Mac reply yet.', 'Mac 暂无回复。')),
          for (final row in rows)
            Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: MozeSelectableText(row)),
        ]));
  }

  Future<void> _confirm(bool Function() active,
      {required String text,
      PhoneTransferPhoto? photo,
      _File? file,
      bool clear = false}) async {
    if (!active() || _composing) return;
    if (!_validText(text) ||
        (photo == null && file == null && text.trim().isEmpty)) {
      _note(t('Choose plain text up to 8 KiB.', '请选择不超过 8 KiB 的纯文本。'));
      return;
    }
    if (RegExp(r'^[a-z][a-z0-9+.-]*://', caseSensitive: false)
            .hasMatch(text.trim()) &&
        !phoneShareLink(text.trim())) {
      _note(t('Use an HTTP or HTTPS link without login details.',
          '请输入不含登录信息的 HTTP 或 HTTPS 链接。'));
      return;
    }
    final preview = await _dialog<bool>(
        t('Send to phone assistant?', '发送给手机助手？'),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${widget.botId} · ${widget.threadId}',
              style: Theme.of(context).textTheme.labelMedium),
          if (photo != null)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Center(
                  child: ClipRSuperellipse(
                    borderRadius: AppRadius.md,
                    child: Image.memory(photo.bytes,
                        height: 136,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) =>
                            const AppIcon(Icons.broken_image_outlined)),
                  ),
                )),
          if (file != null) ...[
            Text('${file.name} · ${file.size} B'),
            if (_relayImageName(file.name))
              Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Center(
                    child: ClipRSuperellipse(
                      borderRadius: AppRadius.md,
                      child: Image.memory(base64Decode(file.data),
                          height: 136,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) =>
                              const AppIcon(Icons.broken_image_outlined)),
                    ),
                  )),
          ],
          if (text.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 12),
                child: MozeSelectableText(text)),
        ]),
        action: t('Send', '发送'));
    if (preview != true || !active() || !widget.enabled || _composing) return;
    final kind = photo != null
        ? 'chat.photo'
        : file != null
            ? 'chat.file'
            : 'chat.send';
    final key = (
      kind,
      photo?.id ?? (file == null ? '' : '${file.name}:${file.data}'),
      text
    );
    if (_uncertain.length >= 6 && !_uncertain.containsKey(key)) {
      throw const FormatException();
    }
    final id = _uncertain.putIfAbsent(key, phoneDeliveryId);
    final result = await widget.request(kind, {
      ..._room,
      'text': text,
      'clientId': id,
      if (photo != null) 'photoId': photo.id,
      if (file != null) ...{'name': file.name, 'data': file.data},
    });
    if (!active()) return;
    if (result.length != 1 || result['accepted'] != true) {
      throw const FormatException();
    }
    _uncertain.remove(key);
    if (clear && widget.controller.text == text && !_composing) {
      widget.controller.clear();
    }
    widget.onChanged();
    if (active()) _note(t('Sent to your phone assistant.', '已发给手机助手。'));
  }

  Future<void> _recent(bool Function() active) async {
    final photos =
        phoneTransferPhotos(await widget.request('photo.recent', const {}));
    if (!active()) return;
    if (photos.isEmpty) {
      _note(t('Choose photos in Moze on your phone, then reopen sharing.',
          '请在手机 Moze 选择照片，再打开协同。'));
      return;
    }
    final selected = await _dialog<PhoneTransferPhoto>(
        t('Selected on phone', '手机已选照片'),
        Builder(
            builder: (ctx) => LayoutBuilder(builder: (_, size) {
                  // The picker contains only the current, explicitly shared selection.
                  // Leave space for a deterministic three-column grid, even at 320dp.
                  const gap = 8.0;
                  final columns = size.maxWidth < 190 ? 2 : 3;
                  final side = ((size.maxWidth - (columns - 1) * gap) / columns)
                      .clamp(44.0, 120.0)
                      .toDouble();
                  return Wrap(spacing: gap, runSpacing: gap, children: [
                    for (final (index, item) in photos.indexed)
                      Semantics(
                        button: true,
                        label: t('Photo ${index + 1} of ${photos.length}',
                            '第 ${index + 1} 张，共 ${photos.length} 张'),
                        child: ElasticPress(
                          child: Material(
                            color: Theme.of(ctx)
                                .colorScheme
                                .surfaceContainerHighest,
                            shape: AppShape.md,
                            clipBehavior: Clip.antiAlias,
                            child: SizedBox.square(
                              dimension: side,
                              child: Stack(fit: StackFit.expand, children: [
                                Image.memory(item.bytes,
                                    fit: BoxFit.cover,
                                    excludeFromSemantics: true,
                                    errorBuilder: (_, __, ___) => const Center(
                                        child: AppIcon(
                                            Icons.broken_image_outlined))),
                                Material(
                                  type: MaterialType.transparency,
                                  child: InkWell(
                                    customBorder: AppShape.md,
                                    onTap: () => Navigator.pop(ctx, item),
                                  ),
                                ),
                              ]),
                            ),
                          ),
                        ),
                      ),
                  ]);
                })));
    if (selected == null || !active() || _composing) return;
    await _confirm(active,
        text: widget.controller.text, photo: selected, clear: true);
  }

  Future<void> _feed(_Feed mode, bool Function() active) async {
    if (mode == _Feed.file) {
      final Object? picked;
      try {
        picked = await mozeFrontendChannel
            .invokeMethod<Object?>('pickPhoneRelayFile');
      } on PlatformException {
        if (active()) {
          _note(t('Choose a file up to 256 KiB.', '请选择不超过 256 KiB 的文件。'));
        }
        return;
      } on MissingPluginException {
        return;
      }
      if (picked == null || !active()) return;
      _File file;
      try {
        file = _pickedFile(picked);
      } catch (_) {
        _note(t('Choose a file up to 256 KiB.', '请选择不超过 256 KiB 的文件。'));
        return;
      }
      await _confirm(active,
          text: widget.controller.text, file: file, clear: true);
      return;
    }
    final input = widget.controller.value;
    String raw;
    if (mode == _Feed.clipboard) {
      final read = await _readClipboardFile(active);
      if (!active() || read.failed) return;
      final file = read.file;
      if (file != null) {
        await _confirm(active,
            text: widget.controller.text, file: file, clear: true);
        return;
      }
      final ClipboardData? data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!active()) return;
      raw = data?.text ?? '';
    } else {
      final selection = input.selection;
      raw = selection.isValid && !selection.isCollapsed
          ? selection.textInside(input.text)
          : input.text;
    }
    if (!active()) return;
    await _confirm(active,
        text: raw, clear: mode == _Feed.selection && input.text == raw);
  }

  Future<({_File? file, bool failed})> _readClipboardFile(
      bool Function() active) async {
    final Object? raw;
    try {
      raw = await mozeFrontendChannel
          .invokeMethod<Object?>('pastePhoneRelayClipboard');
    } on MissingPluginException {
      return (file: null, failed: false);
    } on PlatformException {
      if (active()) {
        _note(t('Paste an image or a file up to 256 KiB.',
            '请粘贴图片或不超过 256 KiB 的文件。'));
      }
      return (file: null, failed: true);
    }
    if (!active() || raw == null) return (file: null, failed: false);
    try {
      return (file: _pickedFile(raw), failed: false);
    } catch (_) {
      if (active()) {
        _note(t('Paste an image or a file up to 256 KiB.',
            '请粘贴图片或不超过 256 KiB 的文件。'));
      }
      return (file: null, failed: true);
    }
  }

  Offset? _menuOrigin(BuildContext anchor) {
    final button = anchor.findRenderObject();
    if (button is! RenderBox || !button.attached || !button.hasSize) {
      return null;
    }
    final bounds = button.localToGlobal(Offset.zero) & button.size;
    Offset? origin;
    anchor.visitAncestorElements((element) {
      if (element.widget is! ChatComposerLayout) return true;
      final panel = element.findRenderObject();
      if (panel is RenderBox && panel.hasSize && panel.attached) {
        final top = panel.localToGlobal(Offset.zero).dy;
        if (bounds.top - top > 10) {
          final right = bounds.center.dx > MediaQuery.sizeOf(anchor).width / 2;
          origin = Offset(right ? bounds.right : bounds.left, top);
        }
      }
      return false;
    });
    return origin;
  }

  Future<void> _openMenu(BuildContext anchor) async {
    if (!mounted || !_ready) return;
    final scheme = Theme.of(context).colorScheme;
    final mac = widget.transfer.isMac;
    PopupMenuItem<String> item(String id, IconData icon, String label,
            {bool selected = false}) =>
        PopupMenuItem<String>(
          value: id,
          enabled: _ready,
          child: Row(children: [
            AppIcon(icon, size: 18, color: selected ? scheme.primary : null),
            const SizedBox(width: 12),
            Expanded(child: Text(label)),
            if (selected) AppIcon(Icons.check, size: 18, color: scheme.primary),
          ]),
        );
    final picked = await showMozeAnchoredMenu<String>(
      context: anchor,
      globalPosition: _menuOrigin(anchor),
      semanticLabel: t('Attachments and options', '附件与输入选项'),
      items: [
        item('photos', Icons.photo_library_outlined,
            t('Phone photos', '手机已选照片')),
        item('files', Icons.attach_file, t('Files', '文件')),
        if (mac)
          item('macReplies', Icons.forum_outlined,
              t('Mac replies', '查看 Mac 回复')),
        const PopupMenuDivider(),
        item(
            'engine',
            mac ? Icons.computer : Icons.phone_android,
            mac
                ? t('Switch to phone model', '切回手机模型')
                : t('Use Mac model', '借用 Mac 模型'),
            selected: mac),
        const PopupMenuDivider(),
        item('selection', Icons.ios_share,
            t('Selected text or link', '选中文字或链接')),
        item('paste', Icons.content_paste_outlined,
            t('Paste and review', '粘贴并预览')),
      ],
    );
    if (!mounted || picked == null) return;
    switch (picked) {
      case 'photos':
        await _run(_recent);
      case 'files':
        await _run((active) => _feed(_Feed.file, active));
      case 'macReplies':
        await _run(_results);
      case 'engine':
        await _run(_engine);
      case 'selection':
        await _run((active) => _feed(_Feed.selection, active));
      case 'paste':
        await _run((active) => _feed(_Feed.clipboard, active));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: widget.transfer,
      builder: (ctx, _) {
        if (widget.asMenu) {
          final scheme = Theme.of(context).colorScheme;
          return Builder(
              builder: (anchor) => ElasticPress(
                    child: IconButton(
                      tooltip: t('Attachments and options', '附件与输入选项'),
                      onPressed:
                          _ready ? () => unawaited(_openMenu(anchor)) : null,
                      icon: AppIcon(Icons.add,
                          size: 22, color: scheme.onSurfaceVariant),
                    ),
                  ));
        }
        final mac = widget.transfer.isMac;
        final ready = _ready;
        Widget action(String label, IconData icon,
                Future<void> Function(bool Function()) operation,
                {bool selected = false}) =>
            ElasticPress(
                child: IconButton(
                    tooltip: label,
                    isSelected: selected,
                    icon: AppIcon(icon, size: 20),
                    onPressed: ready ? () => _run(operation) : null));
        return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (!widget.engineInHeader)
                action(
                    mac
                        ? t('Switch to phone model', '切回手机模型')
                        : t('Use Mac model', '借用 Mac 模型'),
                    mac ? Icons.computer : Icons.phone_android,
                    _engine,
                    selected: mac),
              if (mac)
                action(t('Mac replies', '查看 Mac 回复'), Icons.forum_outlined,
                    _results),
              if (widget.engineInHeader)
                action(t('Choose a file…', '选择文件…'), Icons.attach_file,
                    (active) => _feed(_Feed.file, active)),
              action(t('Phone photos', '手机已选照片'), Icons.photo_library_outlined,
                  _recent),
              if (widget.engineInHeader)
                action(
                    t('Paste and review', '粘贴并预览'),
                    Icons.content_paste_outlined,
                    (active) => _feed(_Feed.clipboard, active)),
              PopupMenuButton<_Feed>(
                tooltip: t('Share with phone assistant', '投喂手机助手'),
                enabled: ready,
                popUpAnimationStyle: MozeMotion.style(context),
                icon: const AppIcon(Icons.ios_share, size: 20),
                onSelected: (mode) => _run((active) => _feed(mode, active)),
                itemBuilder: (ctx) => [
                  PopupMenuItem(
                      value: _Feed.selection,
                      child: Text(t('Selected text or link', '选中文字或链接'))),
                  PopupMenuItem(
                      value: _Feed.clipboard,
                      child: Text(t('Paste and review', '粘贴并预览'))),
                  PopupMenuItem(
                      value: _Feed.file,
                      child: Text(t('Choose a file…', '选择文件…'))),
                ],
              ),
              if (_busy)
                AppIcon(Icons.hourglass_empty,
                    size: 16,
                    semanticLabel: t('Waiting for confirmation', '等待确认')),
            ]));
      });
}

class _MacTargets extends StatefulWidget {
  const _MacTargets({required this.options});
  final List<PhoneMacTarget> options;
  @override
  State<_MacTargets> createState() => _MacTargetsState();
}

class _MacTargetsState extends State<_MacTargets> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    String t(String en, String zh) => mozeT(context, en, zh);
    final needle = query.trim().toLowerCase();
    final filtered = widget.options
        .where((r) =>
            r.title.toLowerCase().contains(needle) ||
            r.thread.toLowerCase().contains(needle))
        .toList();
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(t(
              'Only your next messages go to the selected Mac conversation. Phone history stays on the phone.',
              '切换后，输入的消息会发到所选 Mac 会话。手机历史记录留在手机。')),
          const SizedBox(height: 12),
          TextField(
              onChanged: (text) => setState(() => query = text),
              decoration: InputDecoration(
                  prefixIcon: const AppIcon(Icons.search, size: 20),
                  hintText: t('Search Mac chats', '搜索 Mac 会话'))),
          const SizedBox(height: 8),
          SizedBox(
              height: 240,
              width: 380,
              child: ListView.builder(
                itemCount: filtered.length,
                itemBuilder: (ctx, i) => ListTile(
                  title: Text(filtered[i].title,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(filtered[i].thread,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.pop(ctx, filtered[i]),
                ),
              )),
        ]);
  }
}

/// A dialog belongs to one live phone room. Conceal shared thumbnails and
/// text on loss of focus or authorization; never pop a newer route.
class _LivePreview extends StatefulWidget {
  const _LivePreview({required this.current, required this.child});
  final bool Function() current;
  final Widget child;
  @override
  State<_LivePreview> createState() => _LivePreviewState();
}

class _LivePreviewState extends State<_LivePreview>
    with WidgetsBindingObserver {
  Timer? _watch;
  bool _hidden = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _watch = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!widget.current()) _dismiss();
    });
  }

  void _dismiss() {
    if (!mounted || _hidden) return;
    _watch?.cancel();
    setState(() => _hidden = true);
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _dismiss();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _watch?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _hidden || !widget.current() ? const SizedBox.shrink() : widget.child;
}
