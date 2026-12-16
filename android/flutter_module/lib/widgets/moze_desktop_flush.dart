part of '../main.dart';

// A second isolate must not take over an editor until native persistence
// acknowledges the exact text and attachment list. On failure keep the editor
// alive. The ordinary autosave path catches errors for UI presentation.
Future<bool> mozeFlushDesktopEditor(BuildContext? root,
    {required String threadId,
    required String botId,
    required String groupId}) async {
  if (root == null || !root.mounted || threadId.isEmpty) return false;
  _FlutterChatPageState? state;
  void inspect(Element child) {
    if (state != null) return;
    if (child is StatefulElement && child.state is _FlutterChatPageState) {
      final candidate = child.state as _FlutterChatPageState;
      if (candidate._threadId == threadId &&
          candidate.widget.botId == botId &&
          candidate.widget.groupId == groupId) {
        state = candidate;
      }
      return;
    }
    child.visitChildren(inspect);
  }

  root.visitChildElements(inspect);
  final s = state;
  if (s == null ||
      !s.mounted ||
      s._sending ||
      s._creatingThread ||
      mozeIsComposing(s._composer.value)) {
    return false;
  }
  final epoch = s._draftEpoch;
  final revision = s._textRevision;
  final attachments = s._attachmentRevision;
  final text = s._composer.text;
  final scope = s._draftWorkspace;
  final ids = s._ids;
  bool valid() =>
      s.mounted &&
      s._currentDraft(epoch) &&
      !s._sending &&
      revision == s._textRevision &&
      attachments == s._attachmentRevision &&
      !mozeIsComposing(s._composer.value) &&
      s._composer.text == text;
  bool same(Object? a, Object? b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.keys.every((k) => b.containsKey(k) && same(a[k], b[k]));
    }
    if (a is List && b is List) {
      return a.length == b.length &&
          a.asMap().keys.every((i) => same(a[i], b[i]));
    }
    return a == b;
  }

  try {
    s._flushDraft();
    await _FlutterChatPageState._draftWrites[s._draftKey(ids)];
    final workspace = await scope;
    if (workspace == null || !valid()) return false;
    final args = {...ids, 'draftWorkspace': workspace};
    final saved = await _native.invokeMethod<String>('getChatDraft', args);
    final files = await _native.invokeListMethod<Object?>(
        'getChatAttachmentsDraft', args);
    return valid() && saved == text && same(files, s._pendingAttachments);
  } catch (_) {
    return false;
  }
}
