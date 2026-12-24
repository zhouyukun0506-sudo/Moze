part of 'main.dart';

/// 发送被服务端/本机队列接收后，返回应从输入岛清理的附件 intake id：
/// 只清理由当前输入框挂载、且文件全部属于本次已发附件集合的 intake，
/// 不影响其它独立分享、剪贴板或另一批尚未发送的附件草稿。
List<String> mozeChatIntakeIdsToDismissAfterSend({
  required Iterable<MozeV070Intake> workspaceIntakes,
  required Set<String> trackedIds,
  required List<Map<String, Object?>> sentAttachments,
  required List<Map<String, Object?>> remainingAttachments,
}) {
  if (sentAttachments.isEmpty) return const <String>[];
  bool matchesList(MozeV070FileContent file, List<Map<String, Object?>> list) {
    return list.any((row) {
      return MozeV070DisplayedAttachment(
        path: '${row['localPath'] ?? row['local_path'] ?? row['path'] ?? ''}',
        sha256: row['sha256'] is String ? row['sha256'] as String : '',
        sourceUri: row['sourceUri'] is String
            ? row['sourceUri'] as String
            : (row['uri'] is String ? row['uri'] as String : ''),
      ).matchesFile(file);
    });
  }

  final out = <String>[];
  for (final intake in workspaceIntakes) {
    if (!trackedIds.contains(intake.eventId)) continue;
    if (!const {'attachment', 'camera', 'drop'}.contains(intake.source)) {
      continue;
    }
    if (intake.files.isEmpty) continue;
    final allSent = intake.files.every((f) => matchesList(f, sentAttachments));
    final anyRemaining =
        intake.files.any((f) => matchesList(f, remainingAttachments));
    if (allSent && !anyRemaining) out.add(intake.eventId);
  }
  return out;
}

/// The chat page owns all controller, thread and draft state. This extension
/// renders the controls and delegates persisted changes to that same owner.
extension _ComposerActions on _FlutterChatPageState {
  bool get _androidComposer => defaultTargetPlatform == TargetPlatform.android;
  bool get _macComposer => defaultTargetPlatform == TargetPlatform.macOS;
  bool get _canDictate =>
      (_androidComposer || _macComposer) && _chatLayoutVisible('voice');

  void _openV070VoicePanel({bool startListening = false}) {
    if (!mounted) return;
    if (mozeIsComposing(_composer.value)) {
      _notice(_text(context, 'Finish composing first.', '请先完成当前输入。'));
      return;
    }
    MozeV070IslandCoordinator.shared.request('voice-panel');
    _setComposer(() => _v070VoiceOpen = true);
    if (startListening) {
      unawaited(MozeV070VoiceService.shared.start(
        resumeDraft: MozeV070VoiceService.shared.snapshot.draft,
      ));
    }
  }

  Future<void> _pickV070Intake(String source) async {
    final controller = MozeV070IntakeController.shared;
    final intake = await controller.pickIntoIntake(source: source);
    if (!mounted) return;
    if (intake == null && controller.lastError != null) {
      _notice(controller.lastError!);
    }
  }

  void _insertV070VoiceText(String text) {
    if (!mounted || text.trim().isEmpty) return;
    if (mozeIsComposing(_composer.value)) {
      _notice(_text(
        context,
        'Finish the current IME composition before inserting voice text.',
        '请先完成当前中文组合输入，再填入语音文字。',
      ));
      return;
    }
    final previous = _composer.value;
    final cursor = previous.selection.isValid
        ? previous.selection.end
        : previous.text.length;
    final insert = cursor == 0 ? text : ' $text';
    _composer.value = TextEditingValue(
      text: previous.text.replaceRange(cursor, cursor, insert),
      selection: TextSelection.collapsed(offset: cursor + insert.length),
    );
    _composerFocus.requestFocus();
  }

  void _openV070ScheduleFromChat() {
    if (!mounted) return;
    unawaited(Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeV070SchedulePage(
        workspaceScope: _activeWorkspaceScope,
      ),
    )));
  }

  void _openV070DelegationFromChat() {
    if (!mounted) return;
    unawaited(Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeV070DelegationPage(
        workspaceScope: _activeWorkspaceScope,
      ),
    )));
  }

  void _openV070FollowUpsFromChat() {
    if (!mounted) return;
    unawaited(Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeV070FollowUpsPage(
        workspaceScope: _activeWorkspaceScope,
        onOpenSource: (item) async {
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        },
      ),
    )));
  }

  void _openV070PreferencesFromChat() {
    if (!mounted) return;
    unawaited(Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeV070PreferenceRoutePage(
        workspaceScope: _activeWorkspaceScope,
      ),
    )));
  }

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
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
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
        option('paste', Icons.content_paste_outlined,
            _text(context, 'Paste text, image or file', '粘贴文字、图片或文件')),
        if (_androidComposer) ...[
          option('camera', Icons.camera_alt_outlined,
              _text(context, 'Take photo', '拍照')),
          option('system-camera', Icons.open_in_new,
              _text(context, 'System camera', '系统相机')),
        ],
        const PopupMenuDivider(height: 8),
        if (widget.botId.isNotEmpty)
          option('model', Icons.smart_toy_outlined,
              _text(context, 'Model & thinking', '模型与思考深度')),
        if (_androidComposer &&
            _canDictate &&
            (_composer.text.trim().isNotEmpty ||
                _pendingAttachments.isNotEmpty ||
                run))
          option(
              'voice', Icons.mic_none, _text(context, 'Voice input', '语音输入')),
        option(
          'continuousVoice',
          Icons.graphic_eq_rounded,
          _text(context, 'Continuous voice · keep editing', '连续语音 · 可打断和改口'),
        ),
        option('followUps', Icons.fact_check_outlined,
            _text(context, 'Follow-ups & evidence', '跟进与证据')),
        option('delegate', Icons.devices_other_outlined,
            _text(context, 'Delegate to Mac', '跨设备委托')),
        option('preferences', Icons.tune_rounded,
            _text(context, 'Personal preferences', '个人偏好')),
        option('goal', Icons.flag, _text(context, 'Goal mode', '目标模式'),
            selected: _goalMode),
        option('contextFolder', Icons.folder_open_rounded,
            _text(context, 'Context folder', '资料夹与参考材料')),
        option('handoff', Icons.devices_rounded,
            _text(context, 'Continue on another device', '在另一台设备继续')),
        if (run) ...[
          const PopupMenuDivider(height: 8),
          option('queue', Icons.schedule_outlined,
              _text(context, 'Queue after this run', '本轮后排队'),
              selected: _followUpMode == 'queue'),
          option(
              'steer',
              Icons.tune,
              widget.groupId.isEmpty
                  ? _text(context, 'Steer current run', '引导当前运行')
                  : _text(
                      context, 'Try to steer the queue head', '尝试引导本轮（仅限队首）'),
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
      case 'paste':
        unawaited(_pickV070Intake('clipboard'));
      case 'model':
        await _chooseModel();
      case 'voice':
        await _sendVoiceInput();
      case 'continuousVoice':
        _openV070VoicePanel();
      case 'followUps':
        _openV070FollowUpsFromChat();
      case 'delegate':
        _openV070DelegationFromChat();
      case 'preferences':
        _openV070PreferencesFromChat();
      case 'goal':
        _setComposer(() {
          _goalMode = !_goalMode;
          if (_goalMode) _followUpMode = null;
        });
      case 'contextFolder':
        await _openContextFolderSheet();
      case 'handoff':
        await _openContinuationHandoffSheet();
      case 'queue':
      case 'steer':
        if (_busy) {
          if (_goalMode) {
            if (!mounted) return;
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
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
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
      final workspace = await _verifiedIntakeWorkspace(epoch);
      if (workspace == null || !_currentDraft(epoch)) return;
      _setComposer(() {
        _pendingAttachments.add(attachment);
        _cameraAttachmentId = camera == null ? null : attachment['id'];
        _cameraFlying = camera != null;
      });
      final saved = _saveAttachmentsDraft();
      if (camera != null) await _settleCameraPhoto(camera);
      await saved;
      if (_currentDraft(epoch)) {
        unawaited(MozeV070IntakeController.shared.ingestAttachmentRows(
          workspace,
          [attachment],
          source: 'camera',
          onCreated: (id) => _trackChatIntake(epoch, id),
        ));
      }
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
      {required bool compact, required int index}) {
    final name = attachment['name'] as String? ?? _text(context, 'File', '文件');
    final epoch = _draftEpoch;
    final status = _attachmentStatusFor(attachment, index);
    final chinese = Localizations.localeOf(context)
        .languageCode
        .toLowerCase()
        .startsWith('zh');
    void preview() {
      if (_currentDraft(epoch) && _pendingAttachments.contains(attachment)) {
        if (!status.ok) {
          _notice(_text(
              context,
              'Attachment unavailable. Re-select or remove it.',
              '附件已失效，请重新选择或移除。'));
          return;
        }
        unawaited(_showTranscriptPreview(attachment));
      }
    }

    void remove() {
      if (!_currentDraft(epoch) || !_pendingAttachments.contains(attachment)) {
        return;
      }
      _setComposer(() {
        _pendingAttachments.remove(attachment);
        _attachmentStatuses.remove(mozeAttachmentKey(attachment, index));
      });
      unawaited(_saveAttachmentsDraft());
      if (_currentDraft(epoch)) unawaited(_validateDraftAttachments());
    }

    if (!status.ok) {
      final scheme = Theme.of(context).colorScheme;
      final issueLabel =
          mozeAttachmentIssueText(status.issue!, chinese: chinese);
      return ConstrainedBox(
        key: ValueKey(
            'invalid-attachment-${mozeAttachmentKey(attachment, index)}'),
        constraints: BoxConstraints(
            maxWidth: compact ? 210 : 250, minHeight: compact ? 48 : 56),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: SurfaceLevel.block.colorOf(scheme),
            shape: AppShape.md,
          ),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(10, 4, 4, 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(Icons.error_outline, size: 18, color: scheme.error),
                const SizedBox(width: 8),
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption1
                              .of(context, emphasized: true)),
                      Text(issueLabel,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: MozeStyle.metadata(context)
                              .copyWith(color: scheme.error)),
                      Wrap(
                          spacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            TextButton(
                              onPressed: () =>
                                  unawaited(_replaceChatAttachment(attachment)),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(48, 40),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                                visualDensity: VisualDensity.compact,
                              ),
                              child: Text(_text(context, 'Replace', '重新选择')),
                            ),
                            IconButton(
                              tooltip:
                                  _text(context, 'Remove attachment', '移除附件'),
                              onPressed: remove,
                              constraints: const BoxConstraints.tightFor(
                                  width: 40, height: 40),
                              padding: EdgeInsets.zero,
                              icon: const AppIcon(Icons.close, size: 18),
                            ),
                          ]),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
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

  List<MozeV070DisplayedAttachment> _displayedComposerAttachments() => [
        for (var i = 0; i < _pendingAttachments.length; i++)
          MozeV070DisplayedAttachment(
            path:
                '${_pendingAttachments[i]['localPath'] ?? _pendingAttachments[i]['local_path'] ?? _pendingAttachments[i]['path'] ?? ''}',
            sha256: '${_pendingAttachments[i]['sha256'] ?? ''}',
            sourceUri:
                '${_pendingAttachments[i]['sourceUri'] ?? _pendingAttachments[i]['uri'] ?? ''}',
            displaysNameText:
                !_attachmentStatusFor(_pendingAttachments[i], i).ok ||
                    _pendingAttachments[i]['kind'] != 'image' ||
                    _pendingAttachments[i]['path'] is! String,
          ),
      ];

  bool _isChatComposerAttachedIntake(MozeV070Intake intake) {
    if (!const {'attachment', 'camera', 'drop'}.contains(intake.source)) {
      return false;
    }
    if (!_chatIntakeIds.contains(intake.eventId)) return false;
    if (intake.files.isEmpty || _pendingAttachments.isEmpty) return false;
    final displayed = _displayedComposerAttachments();
    return intake.files.every(
      (file) => displayed.any((d) => d.matchesFile(file)),
    );
  }

  Widget _composerBar(
    ColorScheme scheme, {
    required double availableHeight,
    bool floating = false,
    bool? busyOverride,
    ValueListenable<bool>? hideActionTooltipListenable,
    ValueListenable<bool>? trailingReserveListenable,
    bool invertTrailingReserve = false,
  }) {
    final compact = availableHeight < 300;
    final showTools = _chatLayoutVisible('composerTools');
    final commands = MozeComposerCommands(
      controller: _composer,
      hasAttachments: _pendingAttachments.isNotEmpty,
      hasThread: _threadId?.isNotEmpty == true,
      busy: busyOverride ?? _busy,
      sending: _sending,
      followUp: _followUpMode != null,
      onSend: _send,
      onStop: _stop,
      onVoice: !_canDictate
          ? null
          : _androidComposer
              ? _sendVoiceInput
              : () => _openV070VoicePanel(startListening: true),
      onVoiceExpand: _canDictate ? _openV070VoicePanel : null,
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
              _activeWorkspaceScope == 'local' &&
              await _draftWorkspace == 'local' &&
              await _currentDraftWorkspace() == 'local' &&
              canDrop(),
          onFiles: (files) {
            if (!canDrop() ||
                files.isEmpty ||
                _activeWorkspaceScope != 'local') {
              return;
            }
            _setComposer(() => _pendingAttachments.addAll(files));
            unawaited(_saveAttachmentsDraft());
            unawaited(MozeV070IntakeController.shared.ingestDroppedFiles(
              _activeWorkspaceScope,
              files,
              onCreated: (id) => _trackChatIntake(epoch, id),
            ));
          },
          onFailure: () {
            if (canDrop()) {
              _notice(_text(
                  context, 'Could not add the dropped files.', '未能添加拖入的文件。'));
            }
          },
          child: child,
        );
    final displayedAttachments = _displayedComposerAttachments();
    final attachmentStrip = _pendingAttachments.isEmpty
        ? null
        : SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(10, compact ? 4 : 8, 10, 4),
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (var i = 0; i < _pendingAttachments.length; i++)
                Padding(
                  key: ObjectKey(_pendingAttachments[i]),
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: _draftAttachment(_pendingAttachments[i],
                      compact: compact, index: i),
                ),
            ]),
          );
    final contextFolder = _attachContextFolder
        ? MozeContextFolderStore.shared.activeFolderFor(_activeWorkspaceScope)
        : null;
    final folderCount = contextFolder == null
        ? 0
        : contextFolder.items.where((item) => item.selected).length;
    final hasSummaryContext = _replyTarget != null ||
        _goalMode ||
        _followUpMode != null ||
        _pendingAttachments.isNotEmpty ||
        folderCount > 0;
    final showSummary = _v070VoiceOpen || hasSummaryContext;
    final destination = _title.trim().isEmpty
        ? _text(context, 'Current assistant', '当前助手')
        : _title;
    final workspaceLabel = _activeWorkspaceScope == 'local'
        ? _text(context, 'This device', '本机')
        : _activeWorkspaceScope.startsWith('mac:')
            ? _text(context, 'Mac workspace', 'Mac 工作区')
            : _activeWorkspaceScope;
    return ChatComposerLayout(
      floating: floating,
      trailingReserveListenable: trailingReserveListenable,
      invertTrailingReserve: invertTrailingReserve,
      trailingReserveWidth:
          MediaQuery.sizeOf(context).width >= 360 ? 58.0 : 56.0,
      wrapEditor:
          defaultTargetPlatform == TargetPlatform.macOS ? dropTarget : null,
      availableHeight: availableHeight,
      focusNode: _composerFocus,
      slotOrder: showTools ? slots : slots.where((s) => s != 'tools').toList(),
      attachmentStrip: attachmentStrip,
      tools: Builder(
        builder: (anchor) => ElasticPress(
          child: IconButton(
            tooltip: _text(context, 'Attachments and options', '附件与输入选项'),
            onPressed: () => _showComposerOptions(anchor),
            icon: AppIcon(Icons.add, size: 21, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
      field: MozeComposerField(
        commands: commands,
        focusNode: _composerFocus,
        availableHeight: availableHeight,
      ),
      action: MozeComposerActions(
        commands: commands,
        hideTooltipListenable: hideActionTooltipListenable,
      ),
      contextRows: [
        if (_carryAskStore.itemsFor(_threadId ?? '').isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: CarryAskContextRow(
              items: _carryAskStore.itemsFor(_threadId ?? ''),
              onRemove: (item) =>
                  _carryAskStore.remove(_threadId ?? '', item.refId),
              onMove: (from, to) =>
                  _carryAskStore.reorder(_threadId ?? '', from, to),
              onJumpToSource: (item) => unawaited(_jumpToCarrySource(item)),
              onBuildActionDraft: () =>
                  unawaited(_buildActionDraftFromCarryItems()),
            ),
          ),
        if (showSummary)
          MozeComposerInputIsland(
            embedded: true,
            destination: destination,
            workspaceLabel: workspaceLabel,
            modelLabel: (_modelId?.trim().isNotEmpty ?? false)
                ? (_engine?.trim() ?? '')
                : '',
            expanded: _v070VoiceOpen || _v070ComposerSummaryExpanded,
            onToggleExpanded: () {
              if (_v070VoiceOpen) {
                unawaited(MozeV070VoiceService.shared.stop(
                  reason: 'collapsed',
                  keepDraft: true,
                ));
                _setComposer(() {
                  _v070VoiceOpen = false;
                  _v070ComposerSummaryExpanded = false;
                });
              } else {
                _setComposer(() => _v070ComposerSummaryExpanded =
                    !_v070ComposerSummaryExpanded);
              }
            },
            replyPreview:
                _replyTarget == null ? null : '${_replyTarget?['text'] ?? ''}',
            onCancelReply: () => _setComposer(() {
              _replyTarget = null;
              _v070ComposerSummaryExpanded = false;
            }),
            attachmentCount: _pendingAttachments.length,
            attachmentStrip: null,
            folderName: contextFolder?.name,
            folderCount: folderCount,
            folderScope: contextFolder?.workspace,
            onInspectFolder: contextFolder == null
                ? null
                : () => unawaited(_openContextFolderSheet()),
            onClearFolder: contextFolder == null
                ? null
                : () => _setComposer(() => _attachContextFolder = false),
            goalMode: _goalMode,
            onClearGoalMode: () => _setComposer(() => _goalMode = false),
            followUpMode: _followUpMode,
            onClearFollowUpMode: () => _setComposer(() => _followUpMode = null),
            inlineVoice: _v070VoiceOpen
                ? MozeV070VoicePanel(
                    workspaceScope: _activeWorkspaceScope,
                    embedded: true,
                    entryVisible: true,
                    onInsertText: _insertV070VoiceText,
                    onOpenSchedule: _openV070ScheduleFromChat,
                    onClose: () {
                      if (mounted) {
                        _setComposer(() => _v070VoiceOpen = false);
                      }
                    },
                  )
                : null,
          ),
        MozeV070IntakeQueue(
          workspaceScope: _activeWorkspaceScope,
          suppressAutoExpand:
              _v070VoiceOpen && MozeV070VoiceService.shared.active,
          displayedAttachments: displayedAttachments,
          defaultCollapsedFor: _isChatComposerAttachedIntake,
          scrollableBody: false,
          onOpenSchedule: _openV070ScheduleFromChat,
          maxVisible: 2,
        ),
        MozeV070DelegationIsland(
          workspaceScope: _activeWorkspaceScope,
          margin: const EdgeInsets.only(top: 4),
          onOpenPage: _openV070DelegationFromChat,
        ),
      ],
    );
  }
}
