package com.openmausbot.android.feature.chat

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Bundle
import android.provider.MediaStore
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.openmausbot.android.NativeBackLayer
import com.openmausbot.android.NativePredictivePreview
import com.openmausbot.android.AttachmentSheet
import com.openmausbot.android.BuildConfig
import com.openmausbot.android.OmbMotion
import com.openmausbot.android.R
import com.openmausbot.android.SurfacesActivity
import com.openmausbot.android.core.ui.ShellAppearance
import com.openmausbot.android.core.nav.dispatchOmbBack
import java.io.File

/**
 * The native chat window.
 *
 * A separate activity, like Settings and the phone-first surfaces: the WebView's
 * lifecycle, its predictive back stack and [com.openmausbot.android.WebBackWindows]
 * stay untouched while the native conversation is open. It now serves bots and
 * rooms, lays out two panes at >=700dp, and owns the wave-2 surfaces: approval
 * cards, IUI widgets, image attachments, the thread menu, the model picker,
 * slash commands, mentions, dictation and the Inbox hand-off.
 *
 * Launched by [NativeChatEntry] behind [NativeChatFlags.NATIVE_CHAT] (and by the
 * new native shell's Home), with `botId` or `groupId` and an optional `threadId`.
 */
class ChatNativeActivity : ComponentActivity() {

    companion object {
        /**
         * Debug-build verification hook: the emulator images have no speech
         * recognizer, so the smoke broadcasts the recognizer callbacks into this
         * window (see ChatSpeech.fake*). Ignored outside debug builds.
         */
        const val ACTION_DEBUG_DICTATION = "com.openmausbot.android.debug.CHAT_DICTATION"
    }


    private lateinit var theme: ChatTheme
    private lateinit var controller: ChatController
    private lateinit var root: FrameLayout
    private lateinit var listHost: FrameLayout
    private lateinit var detailHost: FrameLayout

    private var listPage: ChatThreadListPage? = null
    private var threadPage: ChatThreadPage? = null
    private var placeholder: View? = null
    private var attachmentSheet: AttachmentSheet? = null
    private var speech: ChatSpeech? = null
    private var dictationReceiver: BroadcastReceiver? = null
    private var modelSheetPending = false
    private var modelSheet: ChatSheetDialog? = null

    private var botId: String = ""
    private var groupId: String = ""
    private var requestedThreadId: String? = null
    private var skin: String? = null
    private var pendingHighlight: String? = null
    private var pendingMessageId: String? = null
    private var showingThread = false
    private var openedThreadId: String? = null
    private var autoOpenThread = true
    private var destroyed = false
    private var wide = false
    private var pendingCameraUri: Uri? = null

    private val galleryLauncher = registerForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) controller.addAttachment(uri)
    }
    private val filesLauncher = registerForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) controller.addAttachment(uri)
    }
    /** Launched straight into a conversation (deep link/search): Back returns to the caller. */
    private var directThreadLaunch = false

    /** Debug/smoke: attach this file and send it once the upload finishes. */
    private var debugAttachPending = false

    /** Debug/smoke: text to send once the thread has loaded. */
    private var debugSendText: String? = null

    private var debugSendMode: String? = null
    private var debugSendFollowUp: String? = null

    private var debugSendScheduled = false

    private val cameraLauncher = registerForActivityResult(ActivityResultContracts.TakePicture()) { saved ->
        val uri = pendingCameraUri
        pendingCameraUri = null
        if (saved && uri != null) controller.addAttachment(uri)
    }
    private val micPermissionLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) startDictation() else toast(getString(R.string.chat_voice_permission))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)

        botId = intent?.getStringExtra(NativeChatEntry.EXTRA_BOT_ID).orEmpty()
        groupId = intent?.getStringExtra(NativeChatEntry.EXTRA_GROUP_ID).orEmpty()
        requestedThreadId = intent?.getStringExtra(NativeChatEntry.EXTRA_THREAD_ID)?.takeIf { it.isNotBlank() }
        directThreadLaunch = requestedThreadId != null
        skin = intent?.getStringExtra(NativeChatEntry.EXTRA_SKIN)
        val highlight = intent?.getStringExtra(NativeChatEntry.EXTRA_HIGHLIGHT)?.takeIf { it.isNotBlank() }
        val messageId = intent?.getStringExtra(NativeChatEntry.EXTRA_MESSAGE_ID)?.takeIf { it.isNotBlank() }
        if (botId.isBlank() && groupId.isBlank()) {
            finish()
            return
        }
        pendingHighlight = highlight
        pendingMessageId = messageId

        theme = ChatTheme(this, skin)
        applyChrome()
        controller = ChatController(this)
        root = FrameLayout(this).apply { setBackgroundColor(theme.colors.surface) }
        setContentView(root, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))

        listHost = FrameLayout(this)
        detailHost = FrameLayout(this)
        wide = isWide()
        buildPages()
        applyLayout()
        ViewCompat.requestApplyInsets(root)

        onBackPressedDispatcher.addCallback(this, object : NativePredictivePreview({
            if (showingThread && attachmentSheet?.isShowing != true && modelSheet?.isShowing != true) {
                NativeBackLayer(detailHost)
            } else null
        }) {
            override fun commitBack() {
                navigateBack()
            }
        })

        intent?.getStringExtra(NativeChatEntry.EXTRA_DEBUG_SEND)?.trim()?.takeIf { it.isNotEmpty() }?.let { text ->
            android.util.Log.i("OMBChatAttach", "debug send text=${text.take(80)}")
            debugSendText = text
            debugSendMode = intent?.getStringExtra(NativeChatEntry.EXTRA_DEBUG_MODE)
            debugSendFollowUp = intent?.getStringExtra(NativeChatEntry.EXTRA_DEBUG_FOLLOW_UP)
        }
        intent?.getStringExtra(NativeChatEntry.EXTRA_DEBUG_ATTACH)?.trim()?.takeIf { it.isNotEmpty() }?.let { path ->
            android.util.Log.i("OMBChatAttach", "debug attach path=$path")
            debugAttachPending = true
            root.post {
                val uri = android.net.Uri.fromFile(java.io.File(path))
                controller.addAttachment(uri)
            }
        }

        speech = ChatSpeech(this).apply {
            // Debug smoke hook: the emulator has no speech recognizer, so the
            // launch can inject the recognizer callbacks (see ChatSpeech).
            fakePartial = intent?.getStringExtra(NativeChatEntry.EXTRA_FAKE_SPEECH_PARTIAL)
            fakeFinal = intent?.getStringExtra(NativeChatEntry.EXTRA_FAKE_SPEECH_FINAL)
            fakeError = intent?.getStringExtra(NativeChatEntry.EXTRA_FAKE_SPEECH_ERROR)
            listener = object : ChatSpeech.Listener {
                override fun onPartial(text: String) {
                    threadPage?.setDictation(text, true)
                }

                override fun onResult(text: String) {
                    threadPage?.setDictation(text, false)
                }

                override fun onError(message: String?) {
                    threadPage?.setDictation("", false)
                    // The recognizer's own reason (network, no match, busy, ...):
                    // toast for the immediate hint and the in-page banner so it is
                    // still readable after the toast fades.
                    val reason = message?.takeIf { it.isNotBlank() } ?: getString(R.string.chat_voice_failed)
                    threadPage?.showError(reason)
                    toast(reason)
                }

                override fun onFinished() {
                    if (threadPage?.composer?.isListening() == true) threadPage?.setDictation("", false)
                }
            }
        }

        registerDebugDictation()
        controller.attach(listener)
        controller.start(botId.ifBlank { null }, groupId.ifBlank { null }, requestedThreadId)
    }

    /** Debug builds accept the smoke's injected dictation callbacks as a broadcast. */
    private fun registerDebugDictation() {
        if (!BuildConfig.DEBUG) return
        if (dictationReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: android.content.Context?, intent: Intent?) {
                val voice = speech ?: return
                if (intent == null) return
                intent.getStringExtra(NativeChatEntry.EXTRA_FAKE_SPEECH_PARTIAL)?.let { voice.fakePartial = it }
                intent.getStringExtra(NativeChatEntry.EXTRA_FAKE_SPEECH_FINAL)?.let { voice.fakeFinal = it }
                intent.getStringExtra(NativeChatEntry.EXTRA_FAKE_SPEECH_ERROR)?.let { voice.fakeError = it }
            }
        }
        dictationReceiver = receiver
        try {
            ContextCompat.registerReceiver(
                this,
                receiver,
                IntentFilter(ACTION_DEBUG_DICTATION),
                ContextCompat.RECEIVER_EXPORTED,
            )
        } catch (_: Throwable) {
            dictationReceiver = null
        }
    }

    override fun onResume() {
        super.onResume()
        val next = ShellAppearance.resolve(this)
        if (::theme.isInitialized && (next.mode != theme.theme.mode || next.colors.accent != theme.theme.colors.accent)) {
            recreate()
            return
        }
        if (!::controller.isInitialized) return
        controller.onVisibilityChanged(true)
        controller.refresh()
    }

    override fun onPause() {
        if (::controller.isInitialized) {
            saveDraft()
            controller.onVisibilityChanged(false)
        }
        super.onPause()
    }

    override fun onDestroy() {
        destroyed = true
        if (::controller.isInitialized) {
            saveDraft()
            controller.detach(listener)
            controller.close()
        }
        threadPage?.destroy()
        listPage?.destroy()
        attachmentSheet?.dismiss()
        attachmentSheet = null
        modelSheet?.dismiss()
        modelSheet = null
        speech?.destroy()
        speech = null
        dictationReceiver?.let { receiver ->
            try { unregisterReceiver(receiver) } catch (_: Throwable) {}
        }
        dictationReceiver = null
        super.onDestroy()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val nowWide = isWide()
        if (nowWide != wide) {
            wide = nowWide
            applyLayout()
        } else {
            root.requestLayout()
        }
    }

    override fun finish() {
        super.finish()
        overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
    }

    // ------------------------------------------------------------------ pages

    private fun buildPages() {
        if (listPage == null) {
            listPage = ChatThreadListPage(
                context = this,
                theme = theme,
                onBack = { dispatchOmbBack() },
                onThread = { threadId -> openThread(threadId) },
                onRoom = { roomId -> openRoom(roomId) },
                onInbox = { openInbox() },
                onNewThread = { controller.newThread() },
            ).also { page -> listHost.addView(page, matchParent()) }
        }
        if (detailHost.childCount == 0) {
            detailHost.addView(placeholderView(), matchParent())
        }
    }

    private fun placeholderView(): View = FrameLayout(this).apply {
        setBackgroundColor(theme.colors.surface)
        addView(
            theme.textView(getString(R.string.chat_wide_select), theme.colors.faint, theme.type.body).apply {
                gravity = android.view.Gravity.CENTER
                setPadding(theme.dp(24), theme.dp(24), theme.dp(24), theme.dp(24))
            },
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
    }

    private fun matchParent(): FrameLayout.LayoutParams = FrameLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT,
        ViewGroup.LayoutParams.MATCH_PARENT,
    )

    private fun applyLayout() {
        (listHost.parent as? ViewGroup)?.removeView(listHost)
        (detailHost.parent as? ViewGroup)?.removeView(detailHost)
        root.removeAllViews()
        if (wide) {
            val panes = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            panes.addView(listHost, LinearLayout.LayoutParams(theme.dp(360), ViewGroup.LayoutParams.MATCH_PARENT))
            panes.addView(View(this).apply { setBackgroundColor(theme.colors.hairline) }, LinearLayout.LayoutParams(1, ViewGroup.LayoutParams.MATCH_PARENT))
            panes.addView(detailHost, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f))
            root.addView(panes, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ))
        } else {
            root.addView(if (showingThread) detailHost else listHost, matchParent())
        }
        updateSelection()
        ViewCompat.requestApplyInsets(root)
    }

    private fun isWide(): Boolean = resources.configuration.screenWidthDp >= 700

    private fun showListPage() {
        showingThread = false
        controller.bot?.let { listPage?.render(it, controller.group, controller.threads, controller.groups) }
        updateSelection()
        if (wide) {
            if (detailHost.getChildAt(0) !is ChatThreadPage) {
                detailHost.removeAllViews()
                detailHost.addView(placeholderView(), matchParent())
            }
        } else {
            applyLayout()
        }
    }

    private fun showThreadPage() {
        showingThread = true
        val page = ensureThreadPage()
        if (detailHost.getChildAt(0) !== page) {
            detailHost.removeAllViews()
            detailHost.addView(page, matchParent())
        }
        controller.bot?.let { page.setBot(it) }
        controller.group?.let { page.setGroup(it) }
        controller.currentThread?.let { page.setThread(it) }
        page.setModelLabel(controller.bot?.modelLabel)
        page.setBusy(controller.busy)
        page.setStreaming(controller.streamingText)
        page.setConnection(controller.connected, null)
        page.setAttachments(controller.pendingAttachments)
        page.setQueued(controller.queued)
        restoreDraft()
        if (wide) {
            if (detailHost.parent == null) applyLayout()
            updateSelection()
        } else {
            applyLayout()
        }
        ViewCompat.requestApplyInsets(page)
    }

    private fun ensureThreadPage(): ChatThreadPage {
        threadPage?.let { return it }
        val page = ChatThreadPage(
            context = this,
            theme = theme,
            onBack = { dispatchOmbBack() },
            onMenu = { showThreadMenu() },
            onStop = { controller.stop() },
            onAttach = { openAttachmentSheet() },
            onSend = { text, options ->
                ChatDraftStore.clear(this, draftOwnerId(), draftThreadId())
                controller.send(text, options)
            },
            onRespond = { decision -> controller.respondCard(decision) },
            onCancelTurn = { controller.stop() },
            onBranchInfo = { messageId -> controller.branchInfo(messageId) },
            onSwitchBranch = { messageId -> controller.switchBranch(messageId) },
            onDismissCard = { message -> controller.dismissCard(message) },
            onQueueSteer = { queueId -> controller.steerQueued(queueId) },
            onQueueCancel = { queueId -> controller.cancelQueued(queueId) },
            onPickModel = { requestModelPicker() },
            onSlashCommands = { showSlashCommands() },
            onMore = { showComposerMore() },
            onMentions = { showMentionPicker() },
            onMicToggle = { toggleDictation() },
            onCopy = { text -> ChatFiles.copyText(this, text); toast(getString(R.string.chat_copied)) },
            onPressWidget = { messageId, ref, rev, values -> controller.pressWidget(messageId, ref, rev, values) },
            onPrompt = { prompt -> controller.send(prompt) },
            onRemoveAttachment = { localId -> controller.removeAttachment(localId) },
            onMessageLongPress = { message -> showMessageActions(message) },
        )
        page.composer.onTextChanged = { saveDraft() }
        page.setHighlight(pendingHighlight, pendingMessageId)
        pendingHighlight = null
        pendingMessageId = null
        threadPage = page
        return page
    }

    private fun openThread(threadId: String) {
        directThreadLaunch = false
        if (threadId.isBlank()) return
        // The composer belongs to the conversation being left; the draft follows
        // the conversation, not the window.
        saveDraft()
        openedThreadId = threadId
        autoOpenThread = true
        showThreadPage()
        controller.openThread(threadId)
    }

    private fun openRoom(roomId: String) {
        if (roomId.isBlank()) return
        val intent = Intent(this, ChatNativeActivity::class.java).apply {
            putExtra(NativeChatEntry.EXTRA_GROUP_ID, roomId)
            putExtra(NativeChatEntry.EXTRA_SKIN, skin)
        }
        startActivity(intent)
        overridePendingTransition(R.anim.omb_sheet_in, R.anim.omb_fade_out)
    }

    private fun openInbox() {
        val intent = Intent(this, SurfacesActivity::class.java).apply {
            putExtra(SurfacesActivity.EXTRA_SURFACE, "inbox")
        }
        try {
            startActivity(intent)
        } catch (_: Throwable) {
        }
    }

    private fun updateSelection() {
        listPage?.setActiveThread(
            ownerId = controller.group?.id ?: controller.bot?.id,
            threadId = if (showingThread) controller.currentThread?.threadId else null,
        )
    }

    /** Debug/smoke: send the queued text as soon as the conversation is loaded. */
    private fun debugSendWhenThreadReady(text: String, attempt: Int = 0) {
        if (destroyed) return
        if (controller.currentThread != null) {
            debugSendText = null
            android.util.Log.i("OMBChatAttach", "debug send after ${attempt * 500}ms")
            controller.send(
                text,
                ChatController.SendOptions(
                    goal = debugSendMode.equals("goal", ignoreCase = true),
                    followUp = debugSendFollowUp?.takeIf { it == "steer" || it == "queue" },
                ),
            )
            return
        }
        if (attempt >= 40) {
            android.util.Log.w("OMBChatAttach", "debug send gave up: no thread after 20s")
            debugSendText = null
            return
        }
        root.postDelayed({ debugSendWhenThreadReady(text, attempt + 1) }, 500)
    }

    /** Debug/smoke: a cold start can finish the upload before the thread lands. */
    private fun debugSendWhenThreadReady(attempt: Int = 0) {
        if (destroyed || !debugAttachPending) return
        if (controller.currentThread != null) {
            debugAttachPending = false
            android.util.Log.i("OMBChatAttach", "debug attach send after ${attempt * 500}ms")
            controller.send("")
            return
        }
        if (attempt >= 40) {
            android.util.Log.w("OMBChatAttach", "debug attach send gave up: no thread after 20s")
            debugAttachPending = false
            return
        }
        root.postDelayed({ debugSendWhenThreadReady(attempt + 1) }, 500)
    }

    private fun navigateBack() {
        // 1. the overlay layer, 2. the conversation level, 3. the activity.
        if (closeTopOverlay()) return
        saveDraft()
        if (showingThread) {
            if (directThreadLaunch) {
                finish()
                return
            }
            autoOpenThread = false
            showListPage()
            if (!wide) applyLayout()
            controller.refresh()
        } else {
            finish()
        }
    }

    /** Closes the top-most chat overlay; true when one was open. */
    private fun closeTopOverlay(): Boolean {
        val attachment = attachmentSheet
        if (attachment != null && attachment.isShowing) {
            attachment.dismiss()
            attachmentSheet = null
            return true
        }
        val model = modelSheet
        if (model != null && model.isShowing) {
            model.dismiss()
            modelSheet = null
            return true
        }
        return ChatSheets.dismissTop()
    }

    // ------------------------------------------------------------------ drafts

    /** The owner (bot or room) the composer currently belongs to. */
    private fun draftOwnerId(): String? = controller.group?.id ?: controller.bot?.id

    /** The conversation the composer currently belongs to. */
    private fun draftThreadId(): String? =
        controller.currentThread?.threadId ?: openedThreadId ?: requestedThreadId

    /** Persists the composer text so leaving the window does not lose it. */
    private fun saveDraft() {
        val page = threadPage ?: return
        if (!showingThread) return
        ChatDraftStore.save(this, draftOwnerId(), draftThreadId(), page.composer.text())
    }

    /** Puts the stored draft back into the composer for the open conversation. */
    private fun restoreDraft() {
        val page = threadPage ?: return
        if (!showingThread) return
        val draft = ChatDraftStore.load(this, draftOwnerId(), draftThreadId())
        if (page.composer.text() != draft) page.composer.setText(draft)
    }

    // ------------------------------------------------------------- attachments

    private fun openAttachmentSheet() {
        val sheet = AttachmentSheet(this) { mode ->
            when (mode) {
                AttachmentSheet.Mode.CAMERA -> takePhoto()
                AttachmentSheet.Mode.GALLERY -> galleryLauncher.launch(
                    PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                )
                AttachmentSheet.Mode.FILES -> filesLauncher.launch("*/*")
            }
        }
        attachmentSheet = sheet
        sheet.show()
    }

    private fun takePhoto() {
        val directory = File(cacheDir, "captures").apply { mkdirs() }
        val file = File(directory, "photo-${System.currentTimeMillis()}.jpg")
        val uri = try {
            FileProvider.getUriForFile(this, com.openmausbot.android.DiagnosticsExporter.AUTHORITY, file)
        } catch (_: Throwable) {
            toast(getString(R.string.chat_attach_failed))
            return
        }
        pendingCameraUri = uri
        try {
            cameraLauncher.launch(uri)
        } catch (_: Throwable) {
            pendingCameraUri = null
            val capture = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            try {
                startActivity(capture)
            } catch (_: Throwable) {
                toast(getString(R.string.chat_camera_unavailable))
            }
        }
    }

    // ------------------------------------------------------------------- voice

    private fun toggleDictation() {
        val page = threadPage ?: return
        val current = speech
        if (current?.isListening == true) {
            current.stop()
            page.setDictation("", false)
            return
        }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            startDictation()
        } else {
            micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    private fun startDictation() {
        val engine = speech ?: return
        if (!engine.isAvailable()) {
            toast(getString(R.string.chat_voice_unavailable))
            return
        }
        threadPage?.setDictation("", true)
        engine.start()
    }

    // --------------------------------------------------------------- thread menu

    private fun showThreadMenu() {
        val thread = controller.currentThread ?: return
        val items = mutableListOf<ChatSheets.MenuItem>()
        items.add(
            ChatSheets.MenuItem(
                label = getString(R.string.chat_thread_rename),
                iconRes = R.drawable.ic_thread_rename,
                onClick = { renameThread(thread) },
            ),
        )
        items.add(
            ChatSheets.MenuItem(
                label = getString(if (thread.pinned) R.string.chat_thread_unpin else R.string.chat_thread_pin),
                iconRes = R.drawable.ic_thread_pin,
                onClick = { controller.setPinned(!thread.pinned) },
            ),
        )
        items.add(
            ChatSheets.MenuItem(
                label = getString(R.string.chat_thread_export),
                iconRes = R.drawable.ic_thread_share,
                onClick = { controller.exportThread(controller.ownerName) },
            ),
        )
        items.add(
            ChatSheets.MenuItem(
                label = getString(R.string.chat_thread_fork),
                iconRes = R.drawable.ic_thread_fork,
                onClick = { controller.forkThread { newId -> openThread(newId) } },
            ),
        )
        if (controller.bot != null) {
            items.add(
                ChatSheets.MenuItem(
                    label = getString(R.string.chat_thread_compact),
                    iconRes = R.drawable.ic_thread_compact,
                    separatorBefore = true,
                    onClick = { controller.compactThread() },
                ),
            )
            items.add(
                ChatSheets.MenuItem(
                    label = getString(R.string.chat_thread_start_fresh),
                    iconRes = R.drawable.ic_thread_fresh,
                    onClick = { controller.startFresh() },
                ),
            )
        }
        items.add(
            ChatSheets.MenuItem(
                label = getString(R.string.chat_thread_delete),
                iconRes = R.drawable.ic_thread_delete,
                destructive = true,
                separatorBefore = true,
                onClick = { confirmDeleteThread() },
            ),
        )
        ChatSheets.menu(this, theme, thread.title.ifBlank { getString(R.string.chat_thread_menu) }, items)
    }

    private fun renameThread(thread: ChatThread) {
        ChatSheets.prompt(
            this,
            theme,
            getString(R.string.chat_thread_rename),
            getString(R.string.chat_thread_rename_hint),
            thread.title,
            getString(R.string.chat_thread_rename_save),
        ) { value -> controller.renameThread(value) }
    }

    private fun confirmDeleteThread() {
        ChatSheets.confirm(
            this,
            theme,
            getString(R.string.chat_thread_delete),
            getString(R.string.chat_thread_delete_confirm),
            getString(R.string.chat_thread_delete),
        ) { controller.deleteThread() }
    }

    // ---------------------------------------------------------- model / slash

    private fun requestModelPicker() {
        if (controller.isGroup) return
        modelSheetPending = true
        controller.loadModels()
    }

    private fun showModelPicker(catalog: ChatModelCatalog) {
        modelSheet?.dismiss()
        val sheet = ChatSheets.models(
            this,
            theme,
            catalog,
            controller.bot?.instanceId,
            controller.bot?.model,
        ) { option -> controller.setModel(option.instanceId, option.modelId) }
        modelSheet = sheet
    }

    private fun showSlashCommands() {
        if (controller.isGroup) return
        val commands = listOf(
            ChatSheets.SlashCommand("goal", "/goal", getString(R.string.chat_slash_goal), "/goal "),
            ChatSheets.SlashCommand("learn", "/learn", getString(R.string.chat_slash_learn), "/learn "),
            ChatSheets.SlashCommand("setup", "/setup", getString(R.string.chat_slash_setup), "/setup "),
            ChatSheets.SlashCommand("burst", "/burst", getString(R.string.chat_slash_burst), "/burst "),
            ChatSheets.SlashCommand("fork", "/fork", getString(R.string.chat_slash_fork), "/fork"),
        )
        ChatSheets.commands(this, theme, commands) { command ->
            if (command.name == "fork") {
                // /fork is a client action in the web; it forks without sending text.
                threadPage?.composer?.setText("")
                controller.forkThread { newId ->
                    toast(getString(R.string.chat_fork_done))
                    openThread(newId)
                }
                return@commands
            }
            threadPage?.composer?.setText(command.insert)
            threadPage?.composer?.focus()
        }
    }

    private fun showComposerMore() {
        val composer = threadPage?.composer ?: return
        ChatSheets.choices(
            this,
            theme,
            getString(R.string.chat_more),
            listOf(
                ChatSheets.Choice(label = getString(R.string.chat_toggle_goal)) { composer.toggleGoal() },
                ChatSheets.Choice(label = getString(R.string.chat_message_commands)) { showSlashCommands() },
            ),
        )
    }

    private fun showMessageActions(message: com.openmausbot.android.feature.chat.ChatMsg): Boolean {
        val text = message.text
        if (text.isBlank()) return false
        val actions = mutableListOf(
            ChatSheets.Choice(label = getString(R.string.chat_message_copy)) {
                ChatFiles.copyText(this, text)
                toast(getString(R.string.chat_copied))
            },
        )
        if (message.isUser) {
            actions += ChatSheets.Choice(label = getString(R.string.chat_message_edit_as_draft)) {
                threadPage?.composer?.setText(text)
                threadPage?.composer?.focus()
            }
        } else {
            // Retry = send the prompt that produced this answer again.
            actions += ChatSheets.Choice(label = getString(R.string.chat_message_retry)) {
                val index = controller.messages.indexOfFirst { it.id == message.id }
                val prompt = if (index >= 0) {
                    controller.messages.subList(0, index).lastOrNull { it.isUser && it.text.isNotBlank() }
                } else {
                    null
                }
                val promptText = prompt?.text?.trim().orEmpty()
                if (promptText.isBlank()) {
                    toast(getString(R.string.chat_message_retry_no_prompt))
                } else {
                    android.util.Log.i("OMBChatRetry", "retry prompt=${promptText.take(60)}")
                    controller.send(promptText)
                }
            }
        }
        ChatSheets.choices(this, theme, getString(R.string.chat_message_actions), actions)
        return true
    }

    private fun showMentionPicker() {
        val group = controller.group ?: return
        if (group.memberIds.isEmpty()) return
        val choices = group.memberIds.mapIndexed { index, id ->
            val name = group.memberNames.getOrNull(index) ?: id
            ChatSheets.Choice(label = "@$name", subtitle = null) {
                // The composer inserts the `@Name ` text the web picker inserts;
                // the send body then derives mentions:[ids] from that text.
                threadPage?.composer?.insertMention(name)
                threadPage?.composer?.focus()
            }
        }
        ChatSheets.choices(this, theme, getString(R.string.chat_mentions), choices)
    }


    // ----------------------------------------------------------------- listener

    private val listener = object : ChatController.Listener {
        override fun onFleetChanged(bot: ChatBot?, group: ChatGroup?, threads: List<ChatThread>, groups: List<ChatGroup>) {
            if (destroyed) return
            if (!debugSendScheduled) {
                debugSendScheduled = true
                debugSendText?.let { text -> debugSendWhenThreadReady(text) }
            }
            listPage?.render(bot, group, threads, groups)
            threadPage?.let { page ->
                bot?.let { page.setBot(it) }
                group?.let { page.setGroup(it) }
                controller.currentThread?.let { page.setThread(it) }
                page.setModelLabel(bot?.modelLabel)
            }
            updateSelection()
        }

        override fun onMessagesReplaced(
            bot: ChatBot?,
            group: ChatGroup?,
            thread: ChatThread?,
            messages: List<ChatMsg>,
            hasMore: Boolean,
        ) {
            if (destroyed) return
            // The transcript arriving is what opens the conversation: the deep link
            // carries a thread id before the thread object is known locally.
            val opened = thread?.threadId ?: requestedThreadId
            if (opened != null) {
                openedThreadId = opened
                if (!showingThread && autoOpenThread) showThreadPage()
            }
            val page = threadPage ?: return
            bot?.let { page.setBot(it) }
            group?.let { page.setGroup(it) }
            page.setThread(thread)
            page.setMessages(messages)
            page.setStreaming(controller.streamingText)
            page.setBusy(controller.busy)
            page.setAttachments(controller.pendingAttachments)
            page.setQueued(controller.queued)
            // The conversation id can only be known once the transcript lands, so
            // the stored draft is restored here as well as on page entry.
            restoreDraft()
            updateSelection()
        }

        override fun onMessageAppended(message: ChatMsg) {
            if (destroyed || !showingThread) return
            threadPage?.appendMessage(message)
        }

        override fun onMessagePatched(message: ChatMsg) {
            if (destroyed || !showingThread) return
            // A patched row can change height (a final reply replacing a tool row); re-render the page.
            threadPage?.setMessages(controller.messages)
        }

        override fun onStreamingChanged(text: String) {
            if (destroyed || !showingThread) return
            threadPage?.setStreaming(text)
        }

        override fun onBusyChanged(busy: Boolean, turnId: String?) {
            if (destroyed) return
            threadPage?.setBusy(busy)
        }

        override fun onConnectionChanged(connected: Boolean, detail: String?) {
            if (destroyed) return
            listPage?.setConnection(connected, detail)
            threadPage?.setConnection(connected, detail)
        }

        override fun onOperationFailed(message: String) {
            if (destroyed) return
            if (showingThread) {
                threadPage?.showError(message)
            } else {
                Toast.makeText(this@ChatNativeActivity, message, Toast.LENGTH_SHORT).show()
            }
        }

        override fun onAttachmentsChanged(attachments: List<ChatController.PendingAttachment>) {
            if (destroyed) return
            threadPage?.setAttachments(attachments)
            if (debugAttachPending && attachments.isNotEmpty() && attachments.all { it.ready }) {
                android.util.Log.i("OMBChatAttach", "debug attach ready -> wait for thread")
                debugSendWhenThreadReady()
            }
        }

        override fun onQueueChanged(queued: List<ChatController.QueuedSend>) {
            if (destroyed) return
            threadPage?.setQueued(queued)
        }

        override fun onModelsLoaded(catalog: ChatModelCatalog?) {
            if (destroyed) return
            if (!modelSheetPending) return
            modelSheetPending = false
            if (catalog == null || catalog.options.isEmpty()) {
                toast(getString(R.string.chat_model_empty))
            } else {
                showModelPicker(catalog)
            }
        }

        override fun onExported(threadId: String, title: String, markdown: String) {
            if (destroyed) return
            ChatFiles.shareMarkdown(this@ChatNativeActivity, title, markdown)
        }

        override fun onThreadGone(threadId: String) {
            if (destroyed) return
            if (showingThread && controller.currentThread == null) {
                // The conversation no longer exists: its draft goes with it.
                ChatDraftStore.clear(this@ChatNativeActivity, draftOwnerId(), threadId)
                showListPage()
                if (!wide) applyLayout()
            }
        }
    }

    // ---------------------------------------------------------------- chrome

    private fun applyChrome() {
        try {
            window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(theme.colors.surface))
            window.statusBarColor = android.graphics.Color.TRANSPARENT
            window.navigationBarColor = android.graphics.Color.TRANSPARENT
            if (android.os.Build.VERSION.SDK_INT >= 29) {
                window.isNavigationBarContrastEnforced = false
            }
            WindowInsetsControllerCompat(window, window.decorView).apply {
                isAppearanceLightStatusBars = !theme.theme.dark
                isAppearanceLightNavigationBars = !theme.theme.dark
            }
        } catch (_: Throwable) {
        }
    }

    private fun toast(message: String) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
    }
}
