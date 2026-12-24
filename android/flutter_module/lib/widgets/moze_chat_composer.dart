import 'dart:async';

import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat_composer_layout.dart';
import '../core/moze_bridge.dart';
import 'moze_primitives.dart';

export 'moze_draft_attachments.dart';
import 'moze_product_motion.dart';

/// One source of truth for the pointer and the keyboard. The text stays editable
/// while a run is active; only explicitly selected follow-ups may be sent.
class MozeComposerCommands {
  const MozeComposerCommands({
    required this.controller,
    required this.hasAttachments,
    required this.hasThread,
    required this.busy,
    required this.sending,
    required this.followUp,
    required this.onSend,
    required this.onStop,
    this.onVoice,
    this.onVoiceExpand,
    this.onFiles,
    this.onPaste,
  });

  final TextEditingController controller;
  final bool hasAttachments;
  final bool hasThread;
  final bool busy;
  final bool sending;
  final bool followUp;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final VoidCallback? onVoice;
  final VoidCallback? onVoiceExpand;
  final VoidCallback? onFiles;
  final Future<void> Function()? onPaste;

  bool get hasDraft => hasAttachments || controller.text.trim().isNotEmpty;
  bool get canSend =>
      hasThread &&
      !sending &&
      (!busy || followUp) &&
      !mozeIsComposing(controller.value) &&
      hasDraft;

  void submit() {
    if (canSend) onSend();
  }
}

class _EditorKey extends GlobalObjectKey {
  const _EditorKey(FocusNode super.value);
}

class MozeComposerField extends StatelessWidget {
  const MozeComposerField({
    required this.commands,
    required this.focusNode,
    required this.availableHeight,
    super.key,
  });

  final MozeComposerCommands commands;
  final FocusNode focusNode;
  final double availableHeight;

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyUpEvent ||
        !(keyboard.isMetaPressed || keyboard.isControlPressed) ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final send = key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    final attach = key == LogicalKeyboardKey.keyO && commands.onFiles != null;
    final paste = key == LogicalKeyboardKey.keyV && commands.onPaste != null;
    if (!send && !attach && !paste) return KeyEventResult.ignored;
    // Leave bare Enter, ordinary text paste, text selection and IME candidate
    // selection native. The phone chat supplies onPaste so Cmd+V can first
    // check for a screenshot/file that has no text-field paste representation.
    // A consumed shortcut must not fall through to an unintended newline.
    if (event is KeyDownEvent &&
        !mozeIsComposing(commands.controller.value) &&
        (focusNode.context != null &&
            ModalRoute.of(focusNode.context!)?.isCurrent != false)) {
      if (send) {
        commands.submit();
      } else if (attach) {
        commands.onFiles!();
      } else {
        unawaited(commands.onPaste!());
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final desktop = theme.platform == TargetPlatform.macOS;
    final fieldInset = mozeComposerFieldInset(availableHeight);
    final maxHeight = mozeComposerFieldLimit(context, availableHeight);
    final showShortcut = desktop &&
        !commands.busy &&
        !commands.sending &&
        MediaQuery.textScalerOf(context).scale(15) <= 20;
    final prompt = mozeT(context, 'Message', '发消息');
    final fieldStyle = (desktop ? AppTextStyle.subheadline : AppTextStyle.body)
        .of(context)
        .copyWith(leadingDistribution: TextLeadingDistribution.even);
    final fieldStrut = StrutStyle.fromTextStyle(
      fieldStyle,
      leadingDistribution: TextLeadingDistribution.even,
      forceStrutHeight: true,
    );
    final hintStyle = fieldStyle.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final editable = TextField(
      key: _EditorKey(focusNode),
      controller: commands.controller,
      focusNode: focusNode,
      minLines: 1,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      textInputAction: TextInputAction.newline,
      textCapitalization: TextCapitalization.sentences,
      textAlignVertical: TextAlignVertical.center,
      style: fieldStyle,
      strutStyle: fieldStrut,
      decoration: InputDecoration(
        hintText: showShortcut ? null : prompt,
        hint: !showShortcut
            ? null
            : Row(children: [
                Expanded(
                    child: Text(prompt,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: hintStyle,
                        strutStyle: fieldStrut)),
                Semantics(
                  label: mozeT(
                      context, 'Command Return to send', '按 Command 回车发送'),
                  child: IconTheme(
                    data: IconThemeData(
                        color: theme.colorScheme.onSurfaceVariant, size: 15),
                    child: const Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.keyboard_command_key),
                      SizedBox(width: 2),
                      Icon(Icons.keyboard_return),
                    ]),
                  ),
                ),
              ]),
        hintMaxLines: 1,
        hintStyle: hintStyle,
        maintainHintSize: false,
        isDense: true,
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        contentPadding:
            EdgeInsets.symmetric(vertical: fieldInset, horizontal: 4),
      ),
    );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _key,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: 48, maxHeight: maxHeight),
        // RenderAnimatedSize cannot restart with a zero-duration clock while
        // laying out. Keep the same keyed editor if accessibility changes.
        child: MediaQuery.disableAnimationsOf(context)
            ? Center(child: editable)
            : AnimatedSize(
                alignment: Alignment.center,
                duration: MozeMotion.release,
                curve: Curves.easeOutCubic,
                child: editable,
              ),
      ),
    );
  }
}

class MozeComposerActions extends StatelessWidget {
  const MozeComposerActions({
    required this.commands,
    this.hideTooltipListenable,
    super.key,
  });

  final MozeComposerCommands commands;
  final ValueListenable<bool>? hideTooltipListenable;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget buildButtons(bool hideTooltips) =>
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: commands.controller,
          builder: (context, value, _) {
            final draft = commands.hasDraft;
            final voice = !commands.busy && !draft && commands.onVoice != null;
            final submitting = commands.canSend;
            Widget action({required bool stop, required bool mic}) {
              final handle = stop
                  ? commands.onStop
                  : mic
                      ? (mozeIsComposing(value) ? null : commands.onVoice)
                      : submitting
                          ? commands.submit
                          : null;
              return ElasticPress(
                enabled: handle != null,
                child: ComposerRoundAction(
                  label: stop
                      ? mozeT(context, 'Stop', '停止')
                      : mic
                          ? mozeT(
                              context,
                              'Voice input · hold for continuous voice',
                              '语音输入 · 长按连续语音',
                            )
                          : mozeT(context, 'Send', '发送'),
                  showTooltip: !hideTooltips,
                  onPressed: handle,
                  onLongPress: mic && mozeIsComposing(value) == false
                      ? commands.onVoiceExpand
                      : null,
                  icon: stop
                      ? Icons.stop
                      : mic
                          ? Icons.mic_none
                          : Icons.arrow_upward,
                  background: stop
                      ? context.raisedSurfaceLevel.colorOf(scheme)
                      : mic
                          ? Colors.transparent
                          : scheme.primary,
                  foreground: stop
                      ? scheme.onSurface
                      : mic
                          ? scheme.onSurfaceVariant
                          : scheme.onPrimary,
                ),
              );
            }

            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                action(stop: commands.busy, mic: voice),
                if (commands.busy && commands.followUp && draft)
                  action(stop: false, mic: false),
              ],
            );
          },
        );
    final listenable = hideTooltipListenable;
    if (listenable == null) return buildButtons(false);
    return ValueListenableBuilder<bool>(
      valueListenable: listenable,
      builder: (context, hidden, _) => buildButtons(hidden),
    );
  }
}
