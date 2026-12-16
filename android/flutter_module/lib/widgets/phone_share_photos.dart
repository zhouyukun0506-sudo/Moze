import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../design_system/moze_style.dart';
import 'moze_primitives.dart';
import 'moze_product_motion.dart';

/// Selection is local to this phone. No library access is delegated.
class PhoneSharePhotoButton extends StatefulWidget {
  const PhoneSharePhotoButton({required this.macId, super.key});
  final String macId;

  @override
  State<PhoneSharePhotoButton> createState() => _PhoneSharePhotoButtonState();
}

class _PhoneSharePhotoButtonState extends State<PhoneSharePhotoButton> {
  Timer? expiry;
  int count = 0;
  bool busy = false;

  @override
  void didUpdateWidget(PhoneSharePhotoButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.macId != widget.macId) {
      expiry?.cancel();
      count = 0;
      busy = false;
    }
  }

  @override
  void dispose() {
    expiry?.cancel();
    super.dispose();
  }

  Future<void> _pick(bool clear) async {
    if (busy) return;
    final id = widget.macId;
    final en = Localizations.localeOf(context).languageCode != 'zh';
    setState(() => busy = true);
    try {
      final reply = await mozeFrontendChannel.invokeMethod<Object?>(
          clear ? 'clearRelayPhotos' : 'chooseRelayPhotos', {'id': id});
      if (!mounted || widget.macId != id) return;
      if (clear && reply != true) throw const FormatException();
      if (!clear && reply == 0) return;
      if (!clear && (reply is! int || reply < 1 || reply > 6)) {
        throw const FormatException();
      }
      expiry?.cancel();
      setState(() => count = clear ? 0 : reply as int);
      if (!clear) {
        expiry = Timer(const Duration(minutes: 5), () {
          if (mounted && widget.macId == id) setState(() => count = 0);
        });
      }
    } catch (_) {
      if (mounted && widget.macId == id) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(en
                ? 'Choose up to six images, 12 MiB each.'
                : '请选择最多 6 张照片，每张不超过 12 MiB。')));
      }
    } finally {
      if (mounted && widget.macId == id) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String en, String zh) => mozeT(context, en, zh);
    final colors = Theme.of(context).colorScheme;
    final motion = !MediaQuery.disableAnimationsOf(context);
    final caption = count == 0
        ? t('Choose photos for Mac', '为 Mac 选择照片')
        : t('$count selected · 5 min', '已选 $count 张 · 5 分钟有效');
    return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        runSpacing: 4,
        children: [
          ElasticPress(
              child: TextButton.icon(
            style: TextButton.styleFrom(
              minimumSize: const Size(44, 44),
              backgroundColor: count > 0
                  ? colors.primaryContainer
                  : colors.surfaceContainerHigh,
              foregroundColor:
                  count > 0 ? colors.onPrimaryContainer : colors.primary,
              shape: AppShape.md,
            ),
            onPressed: busy ? null : () => _pick(false),
            icon: AnimatedSwitcher(
                duration: motion ? MozeMotion.release : Duration.zero,
                child: busy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : AppIcon(
                        count > 0
                            ? Icons.check_circle_outline
                            : Icons.photo_library_outlined,
                        key: ValueKey(count > 0),
                        size: MozeStyle.iconSize)),
            label: Semantics(
                liveRegion: true,
                child: Text(caption,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontFeatures: [FontFeature.tabularFigures()]))),
          )),
          ElasticPress(
              child: IconButton(
            style: IconButton.styleFrom(minimumSize: const Size(44, 44)),
            tooltip: t('Withdraw photo selection', '撤回已选照片'),
            onPressed: busy ? null : () => _pick(true),
            icon: const AppIcon(Icons.clear, size: 18),
          )),
        ]);
  }
}
