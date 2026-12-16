part of 'main.dart';

/// The chat page owns all controller, thread and draft state. This extension
/// renders the controls and delegates persisted changes to that same owner.
extension _ComposerActions on _FlutterChatPageState {
  bool get _androidComposer => defaultTargetPlatform == TargetPlatform.android;
  bool get _canDictate => _androidComposer && _chatLayoutVisible('voice');

  // A long draft can put the add button several lines below the top of
  // the editor. Keep the popup on the button's side, clear of those lines.
  Offset? _composerPopupOrigin(BuildContext trigger) {
    final button = trigger.findRenderObject();
    if (button is! RenderBox || !button.hasSize || !button.attached) {
      return null;
    }
    final bounds = button.localToGlobal(Offset.zero) & button.size;
    Offset? origin;
    trigger.visitAncestorElements((element) {
      if (element.widget is! ChatComposerLayout) return true;
      final panel = element.findRenderObject();
      if (panel is RenderBox && panel.hasSize && panel.attached) {
        final top = panel.localToGlobal(Offset.zero).dy;
        if (bounds.top - top > 10) {
          final right = bounds.center.dx > MediaQuery.sizeOf(trigger).width / 2;
          origin = Offset(right ? bounds.right : bounds.left, top);
        }
      }
      return false;
    });
    return origin;
  }

  Future<void> _showComposerOptions([BuildContext? anchor]) async {
    final trigger = anchor ?? context;
    if (!trigger.mounted || ModalRoute.of(trigger)?.isCurrent == false) return;
    final epoch = _draftEpoch;
    final run = _busy;
    PopupMenuItem<String> option(
      String value,
      IconData icon,
      String label, {
      bool selected = false,
    }) =>
        PopupMenuItem<String>(
          value: value,
          child: Row(children: [
            AppIcon(icon,
                size: MozeStyle.iconSize,
                color: selected ? Theme.of(context).colorScheme.primary : null),
            const SizedBox(width: MozeStyle.inset),
            Expanded(
                child:
                    Text(label, style: Theme.of(context).textTheme.bodyMedium)),
            if (value == 'files' &&
                defaultTargetPlatform == TargetPlatform.macOS) ...[
              const SizedBox(width: 8),
              const Icon(Icons.keyboard_command_key, size: 14),
              Text('O', style: Theme.of(context).textTheme.labelMedium),
            ],
            if (selected) ...[
              const SizedBox(width: 6),
              AppIcon(Icons.check,
                  size: 18, color: Theme.of(context).colorScheme.primary),
            ],
          ]),
        );
    final action = await showMozeAnchoredMenu<String>(
      context: trigger,
      globalPosition: _composerPopupOrigin(trigger),
      requestFocus: !_composerFocus.hasFocus,
      semanticLabel: _text(context, 'Attachments and options', '附件与输入选项'),
      items: [
        option('photos', Icons.photo_library_outlined,
            _text(context, 'Photos', '照片')),
        option('files', Icons.attach_file, _text(context, 'Files', '文件')),
        if (_androidComposer) ...[
          option('camera', Icons.camera_alt_outlined,
              _text(context, 'Take photo', '拍照')),
          option('system-camera', Icons.open_in_new,
              _text(context, 'System camera', '系统相机')),
        ],
        const PopupMenuDivider(),
        if (widget.botId.isNotEmpty)
          option('model', Icons.smart_toy_outlined,
              _text(context, 'Model & thinking', '模型与思考深度')),
        if (_canDictate &&
            (_composer.text.trim().isNotEmpty ||
                _pendingAttachments.isNotEmpty ||
                run))
          option(
              'voice', Icons.mic_none, _text(context, 'Voice input', '语音输入')),
        option('goal', Icons.flag, _text(context, 'Goal mode', '目标模式'),
            selected: _goalMode),
        if (run) ...[
          const PopupMenuDivider(),
          option('queue', Icons.schedule_outlined,
              _text(context, 'Queue after this run', '本轮后排队'),
              selected: _followUpMode == 'queue'),
          option('steer', Icons.tune,
              widget.groupId.isEmpty
                  ? _text(context, 'Steer current run', '引导当前运行')
                  : _text(context, 'Try to steer the queue head', '尝试引导本轮（仅限队首）'),
              selected: _followUpMode == 'steer'),
        ],
      ],
    );
    if (!_currentDraft(epoch) || !trigger.mounted || action == null) return;
    switch (action) {
      case 'camera':
      case 'files':
        if (_androidComposer) {
          await _showComposerAttachmentSheet(action, trigger);
        } else {
          await _addChatAttachments('files');
        }
      case 'system-camera':
        if (await _requestChatCamera() && _currentDraft(epoch)) {
          await _addChatAttachments('camera');
        }
      case 'photos':
        await _addChatAttachments('photos');
      case 'model':
        await _chooseModel();
      case 'voice':
        await _sendVoiceInput();
      case 'goal':
        _setComposer(() {
          _goalMode = !_goalMode;
          if (_goalMode) _followUpMode = null;
        });
      case 'queue':
      case 'steer':
        if (_busy) {
          if (_goalMode) {
            _notice(_text(context, _SendIssue.goal.en, _SendIssue.goal.zh));
            return;
          }
          _setComposer(
              () => _followUpMode = _followUpMode == action ? null : action);
        }
    }
  }

  // Only the camera and Android's explicit file permission flow need a sheet.
  // The first tap never grants broader access nor drops the keyboard.
  Future<void> _showComposerAttachmentSheet(
      String panel, BuildContext trigger) async {
    final epoch = _draftEpoch;
    final cameraPanel = panel == 'camera';
    var busy = false;
    var fileAccess = false;
    var fileAccessError = false;
    if (cameraPanel) {
      if (!await _requestChatCamera()) return;
    } else {
      try {
        fileAccess =
            await _native.invokeMethod<bool>('getAllFilesAccess') ?? false;
      } on PlatformException {
        fileAccessError = true;
      } on MissingPluginException {
        fileAccessError = true;
      }
    }
    if (!mounted ||
        !_currentDraft(epoch) ||
        !trigger.mounted ||
        ModalRoute.of(trigger)?.isCurrent == false) {
      return;
    }
    ModalRoute<Object>? sheet;
    final action = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: MozeMotion.style(context),
      backgroundColor: Colors.transparent,
      builder: (context) {
        sheet = ModalRoute.of<Object>(context);
        return PredictiveBackStep(
          enabled: true,
          onBack: () => Navigator.pop(context, 'options'),
          builder: (context, drag) => Transform.translate(
            offset: Offset(drag * MediaQuery.sizeOf(context).width, 0),
            child: cameraPanel
                ? const ChatCameraSheet()
                : StatefulBuilder(builder: (context, updateSheet) {
                    return Material(
                      color: Theme.of(context)
                              .bottomSheetTheme
                              .modalBackgroundColor ??
                          SurfaceLevel.page
                              .colorOf(Theme.of(context).colorScheme),
                      shape: AppShape.top(AppCorner.xl),
                      clipBehavior: Clip.hardEdge,
                      child: SafeArea(
                        top: false,
                        child: SingleChildScrollView(
                          primary: false,
                          child: _composerFileOptions(
                            context,
                            granted: fileAccess,
                            requestPending: busy,
                            requestFailed: fileAccessError,
                            onBack: () => Navigator.pop(context, 'options'),
                            onPick: () => Navigator.pop(context, 'files'),
                            onRequest: () async {
                              if (busy || !_currentDraft(epoch)) return;
                              updateSheet(() {
                                busy = true;
                                fileAccessError = false;
                              });
                              try {
                                fileAccess = await _native.invokeMethod<bool>(
                                        'requestAllFilesAccess') ??
                                    false;
                              } on PlatformException {
                                fileAccessError = true;
                              } on MissingPluginException {
                                fileAccessError = true;
                              } finally {
                                if (context.mounted) {
                                  updateSheet(() => busy = false);
                                }
                              }
                            },
                          ),
                        ),
                      ),
                    );
                  }),
          ),
        );
      },
    );
    if (!_currentDraft(epoch) || action == null) return;
    if (action == 'options') {
      await sheet?.completed;
      if (_currentDraft(epoch) && trigger.mounted) {
        await _showComposerOptions(trigger);
      }
    } else if (action == 'files') {
      await _addChatAttachments('files');
    } else if (action is CameraDraftResult || action is Map<String, Object?>) {
      final camera = action is CameraDraftResult ? action : null;
      final attachment = camera?.attachment ?? action as Map<String, Object?>;
      _setComposer(() {
        _pendingAttachments.add(attachment);
        _cameraAttachmentId = camera == null ? null : attachment['id'];
        _cameraFlying = camera != null;
      });
      final saved = _saveAttachmentsDraft();
      if (camera != null) await _settleCameraPhoto(camera);
      await saved;
      await sheet?.completed;
      if (_currentDraft(epoch)) _composerFocus.requestFocus();
    }
  }

  Widget _composerFileOptions(
    BuildContext context, {
    required bool granted,
    required bool requestPending,
    required bool requestFailed,
    required VoidCallback onBack,
    required VoidCallback onPick,
    required VoidCallback onRequest,
  }) =>
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: BackButton(onPressed: onBack),
            title: Text(_text(context, 'Files', '文件')),
          ),
          ListTile(
            leading: const AppIcon(Icons.attach_file),
            title: Text(_text(context, 'Choose files', '选择本次附件')),
            onTap: onPick,
          ),
          ListTile(
            leading: AppIcon(granted
                ? Icons.check_circle_outline
                : Icons.folder_shared_outlined),
            title: Text(granted
                ? _text(context, 'Phone file access granted', '手机文件访问已授权')
                : _text(context, 'Grant phone file access', '申请手机文件访问权限')),
            subtitle: Text(requestFailed
                ? _text(context, 'Android could not open file access settings.',
                    '无法打开 Android 文件授权页面。')
                : _text(
                    context,
                    'Let the bot search and read shared files in chat.',
                    '授权后可以在对话里让机器人查找和读取共享文件。')),
            trailing: granted ? null : const AppIcon(Icons.chevron_right),
            onTap: granted || requestPending ? null : onRequest,
          ),
          const SizedBox(height: 8),
        ],
      );

  Future<void> _settleCameraPhoto(CameraDraftResult camera) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    Rect? destination() {
      final box =
          _cameraThumbnail.currentContext?.findRenderObject() as RenderBox?;
      return box != null && box.hasSize
          ? box.localToGlobal(Offset.zero) & box.size
          : null;
    }

    final target = destination();
    if (target == null ||
        camera.viewport.isEmpty ||
        MediaQuery.disableAnimationsOf(context)) {
      _setComposer(() => _cameraFlying = false);
      return;
    }
    const duration = Duration(milliseconds: 240);
    final entry = OverlayEntry(
        builder: (context) => TweenAnimationBuilder<double>(
              duration: duration,
              curve: Curves.easeOutCubic,
              tween: Tween(begin: 0, end: 1),
              child: Image(
                  image: camera.photo,
                  fit: BoxFit.cover,
                  excludeFromSemantics: true),
              builder: (context, fraction, photo) => Positioned.fromRect(
                rect: Rect.lerp(
                    camera.viewport, destination() ?? target, fraction)!,
                child: IgnorePointer(
                    child: ClipRRect(
                  borderRadius: BorderRadius.circular(24 - fraction * 10),
                  child: photo,
                )),
              ),
            ));
    _cameraFlight = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
    await Future<void>.delayed(duration);
    if (!mounted || _cameraFlight != entry) return;
    entry.remove();
    entry.dispose();
    _cameraFlight = null;
    _setComposer(() => _cameraFlying = false);
  }

  Widget _draftAttachment(Map<String, Object?> attachment,
      {required bool compact}) {
    final name = attachment['name'] as String? ?? _text(context, 'File', '文件');
    final epoch = _draftEpoch;
    void preview() {
      if (_currentDraft(epoch) && _pendingAttachments.contains(attachment)) {
        unawaited(_showTranscriptPreview(attachment));
      }
    }

    void remove() {
      if (!_currentDraft(epoch) || !_pendingAttachments.contains(attachment)) {
        return;
      }
      _setComposer(() => _pendingAttachments.remove(attachment));
      unawaited(_saveAttachmentsDraft());
    }

    if (attachment['kind'] == 'image' && attachment['path'] is String) {
      final tile = DraftImageTile(
        key: ValueKey(attachment['id']),
        path: attachment['path'] as String,
        name: name,
        removeLabel: _text(context, 'Remove image', '移除照片'),
        onRemove: remove,
        onPreview: preview,
        dimension: compact ? 60 : 84,
      );
      return _cameraAttachmentId != null &&
              _cameraAttachmentId == attachment['id']
          ? IgnorePointer(
              key: _cameraThumbnail,
              ignoring: _cameraFlying,
              child: Opacity(opacity: _cameraFlying ? 0 : 1, child: tile),
            )
          : tile;
    }
    return InputChip(
      backgroundColor:
          SurfaceLevel.block.colorOf(Theme.of(context).colorScheme),
      avatar: const AppIcon(Icons.attach_file, size: 16),
      label: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 155),
        child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      onPressed: preview,
      deleteButtonTooltipMessage: _text(context, 'Remove attachment', '移除附件'),
      onDeleted: remove,
    );
  }

  List<String> _composerSlotOrder() {
    final rows = MozeLayoutStore.shared.config.pages['chat'] ?? const [];
    const slotById = {
      'composerTools': 'tools',
      'composerField': 'field',
      'sendAction': 'action',
    };
    final ordered = <String>[
      for (final row in rows)
        if (slotById.containsKey(row['id'])) slotById['${row['id']}']!,
    ];
    for (final slot in const ['tools', 'field', 'action']) {
      if (!ordered.contains(slot)) ordered.add(slot);
    }
    return ordered.toSet().toList(growable: false);
  }

  Widget _composerBar(ColorScheme scheme, {required double availableHeight}) {
    final compact = availableHeight < 300;
    final showTools = _chatLayoutVisible('composerTools');
    final commands = MozeComposerCommands(
      controller: _composer,
      hasAttachments: _pendingAttachments.isNotEmpty,
      hasThread: _threadId?.isNotEmpty == true,
      busy: _busy,
      sending: _sending,
      followUp: _followUpMode != null,
      onSend: _send,
      onStop: _stop,
      onVoice: _canDictate ? _sendVoiceInput : null,
      onFiles: showTools ? () => _addChatAttachments('files') : null,
    );
    final slots = _composerSlotOrder();
    final epoch = _draftEpoch;
    final thread = _threadId;
    bool canDrop() =>
        mounted &&
        _currentDraft(epoch) &&
        thread == _threadId &&
        thread?.isNotEmpty == true &&
        !_sending &&
        _chatLayoutVisible('composerTools') &&
        ModalRoute.isCurrentOf(context) == true;

    Widget dropTarget(Widget child) => MozeComposerDropTarget(
          scope: (this, epoch, thread),
          enabled: showTools && !_sending && thread?.isNotEmpty == true,
          isCurrent: () async =>
              canDrop() &&
              await _draftWorkspace == 'local' &&
              await _currentDraftWorkspace() == 'local' &&
              canDrop(),
          onFiles: (files) {
            if (!canDrop() || files.isEmpty) return;
            _setComposer(() => _pendingAttachments.addAll(files));
            unawaited(_saveAttachmentsDraft());
          },
          onFailure: () {
            if (canDrop()) {
              _notice(_text(
                  context, 'Could not add the dropped files.', '未能添加拖入的文件。'));
            }
          },
          child: child,
        );
    return ChatComposerLayout(
      wrapEditor:
          defaultTargetPlatform == TargetPlatform.macOS ? dropTarget : null,
      availableHeight: availableHeight,
      focusNode: _composerFocus,
      slotOrder: showTools ? slots : slots.where((s) => s != 'tools').toList(),
      attachmentStrip: _pendingAttachments.isEmpty
          ? null
          : SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(10, compact ? 4 : 8, 10, 4),
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final attachment in _pendingAttachments)
                  Padding(
                    key: ObjectKey(attachment),
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: _draftAttachment(attachment, compact: compact),
                  ),
              ]),
            ),
      tools: Builder(
        builder: (anchor) => ElasticPress(
          child: IconButton(
            tooltip: _text(context, 'Attachments and options', '附件与输入选项'),
            onPressed: () => _showComposerOptions(anchor),
            icon: AppIcon(Icons.add, size: 22, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
      field: MozeComposerField(
        commands: commands,
        focusNode: _composerFocus,
        availableHeight: availableHeight,
      ),
      action: MozeComposerActions(commands: commands),
      contextRows: [
        if (_replyTarget != null || _goalMode || _followUpMode != null)
          ChatComposerContextStrip(
            showModelPill: false,
            modelLabel: null,
            onChooseModel: _chooseModel,
            goalMode: _goalMode,
            onClearGoalMode: () => _setComposer(() => _goalMode = false),
            followUpMode: _followUpMode,
            onClearFollowUpMode: () => _setComposer(() => _followUpMode = null),
            replyPreview:
                _replyTarget == null ? null : '${_replyTarget?['text'] ?? ''}',
            onCancelReply: () => _setComposer(() => _replyTarget = null),
          ),
      ],
    );
  }
}
