package com.openmausbot.android

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Intent
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/**
 * Accessibility Phone Control: the AI's hands on the phone.
 *
 * Every entry point (UI tree, tap, swipe, type) first runs the safety guard:
 *
 * 1. sensitive screen? (permission dialogs, security/permission centers,
 *    installers, banking/payment packages, password fields) -> refuse with
 *    `blocked_by_safety_policy`;
 * 2. paused? (Live Update notification pause flag) -> refuse with
 *    `blocked_by_safety_policy: paused`. IDLE is NOT paused — an idle phone
 *    is exactly when a fresh agent task starts.
 *
 * Gestures run synchronously: the stroke is dispatched with a
 * [GestureResultCallback] and the call returns only after the gesture
 * completes and the UI settles (accessibility events quiet for 150ms,
 * bounded at ~450ms). The visual layer stays on continuously — the Apple
 * Intelligence glow is kept lit via [touchActivity] across multi-step tasks
 * and fades out on its own ~1800ms after the last activity. The overlay is
 * TYPE_ACCESSIBILITY_OVERLAY with NOT_TOUCHABLE — it never intercepts a
 * real finger.
 */
class MausBotAccessibilityService : AccessibilityService() {

    private val handler = Handler(Looper.getMainLooper())
    private var overlay: AiOverlayController? = null

    /** Serialized phone gestures: MCP calls may race from several clients. */
    private val gestureLock = Any()

    /** Last time a window/content/scroll accessibility event arrived. */
    @Volatile private var lastUiEventAt = 0L
    private val uiEventGate = Object()

    @Volatile private var uiEventSerial = 0L

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        overlay = AiOverlayController(this)
        HarnessContextHolder.set(this)
        Log.i(TAG, "accessibility phone control connected")
    }

    override fun onUnbind(intent: Intent?): Boolean {
        overlay?.detachAll()
        overlay = null
        if (instance === this) instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        overlay?.detachAll()
        overlay = null
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Event-driven settle support: UI-tree waits and post-gesture quiet
        // detection wake on these instead of polling blindly.
        when (event?.eventType) {
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED,
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED,
            AccessibilityEvent.TYPE_VIEW_SCROLLED,
            -> {
                lastUiEventAt = System.currentTimeMillis()
                synchronized(uiEventGate) {
                    uiEventSerial++
                    uiEventGate.notifyAll()
                }
            }
        }
    }

    override fun onInterrupt() {}

    /** The agent task state changed (bridge/notification); kill the glow on terminal states. */
    fun onAgentTaskStateChanged(state: AgentTaskTracker.State) {
        when (state) {
            AgentTaskTracker.State.IDLE,
            AgentTaskTracker.State.DONE,
            AgentTaskTracker.State.ERROR,
            AgentTaskTracker.State.PAUSED,
            -> handler.post { overlay?.fadeAll() }
            else -> Unit
        }
    }

    /** Stops all AI phone activity immediately (the notification's Stop button). */
    fun stopEverythingForSafety() {
        handler.post {
            overlay?.detachAll()
            overlay = AiOverlayController(this)
        }
    }

    // ------------------------------------------------------------ safety

    /**
     * True only when the user explicitly paused the agent. IDLE is NOT a
     * paused state: bots read `paused` from android_ui_tree and a stale
     * "paused while idle" report makes them abort mid-task.
     */
    private fun pausedByUser(): Boolean {
        if (AgentTaskTracker.current().state == AgentTaskTracker.State.PAUSED) return true
        // The :harness process writes the store too; agree with it so both
        // processes report the same thing.
        return try {
            AgentTaskStore.read(applicationContext).state == AgentTaskTracker.State.PAUSED
        } catch (_: Throwable) {
            true // unknown durable state: fail closed
        }
    }

    /** Durable task state is authoritative across :harness and :app. */
    private fun taskStateWire(): String {
        val memory = AgentTaskTracker.current().state
        val stored = try {
            AgentTaskStore.read(applicationContext).state
        } catch (_: Throwable) {
            null
        }
        if (memory == AgentTaskTracker.State.PAUSED || stored == AgentTaskTracker.State.PAUSED) return "paused"
        return when {
            stored != null && stored != AgentTaskTracker.State.IDLE -> stored.wire
            memory != AgentTaskTracker.State.IDLE -> memory.wire
            stored != null -> stored.wire
            else -> memory.wire
        }
    }

    private class Guard(val blocked: Boolean, val reason: String)

    private fun guard(
        needPasswordScan: Boolean,
        displayId: Int = android.view.Display.DEFAULT_DISPLAY,
        expectedPackage: String? = null,
        checkScreen: Boolean = true,
    ): Guard {
        val paused = try {
            pausedByUser()
        } catch (_: Throwable) {
            null
        }
        val keyguard: Boolean? = try {
            (getSystemService(KEYGUARD_SERVICE) as? android.app.KeyguardManager)?.isKeyguardLocked
        } catch (_: Throwable) {
            null
        }
        val root = rootFor(displayId)
        val refusal = AutomationPolicy.guardRefusal(
            paused = paused,
            taskState = taskStateWire(),
            keyguardLocked = keyguard,
            rootAvailable = root != null,
            rootPackage = root?.packageName?.toString(),
            hasPasswordField = root != null && treeHasPasswordNode(root, 0),
            requireActiveTask = needPasswordScan,
            expectedPackage = expectedPackage,
            checkScreen = checkScreen,
        )
        if (refusal != null) return Guard(true, refusal)
        val pkg = root?.packageName?.toString().orEmpty()
        // Focused overlay windows only: the status bar / IME layers are always
        // present and must not block; a focused SystemUI window (keyguard,
        // pulled-down shade) or a permission dialog must.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            for (window in windows.orEmpty()) {
                if (!window.isActive && !window.isFocused) continue
                val windowRoot = window.root ?: continue
                val windowPkg = windowRoot.packageName?.toString().orEmpty()
                if (windowPkg.isNotBlank() && windowPkg != pkg && AutomationPolicy.isSensitivePackage(windowPkg)) {
                    return Guard(true, "blocked_by_safety_policy: sensitive overlay ($windowPkg)")
                }
            }
        }
        return Guard(false, pkg)
    }

    private fun isSensitivePackage(pkg: String): Boolean = AutomationPolicy.isSensitivePackage(pkg)

    private fun treeHasPasswordNode(node: AccessibilityNodeInfo?, depth: Int): Boolean {
        if (node == null || depth > 14) return false
        if (node.isPassword) return true
        for (index in 0 until node.childCount) {
            val child = node.getChild(index) ?: continue
            val found = treeHasPasswordNode(child, depth + 1)
            if (found) return true
        }
        return false
    }

    // ------------------------------------------------------------- ui tree

    fun uiTree(): JSONObject = uiTree("", DEFAULT_MAX_NODES, android.view.Display.DEFAULT_DISPLAY)

    /** Multi-display entry (Milestone 12 Part 4): displayId 0 = main screen. */
    fun uiTree(displayId: Int): JSONObject = uiTree("", DEFAULT_MAX_NODES, displayId)

    fun uiTree(query: String, maxNodes: Int, displayId: Int = android.view.Display.DEFAULT_DISPLAY): JSONObject {
        // Observation checks the same lock/sensitive/password rules as input;
        // idle is not an exemption.
        val checked = guard(needPasswordScan = true, displayId = displayId)
        if (checked.blocked) throw SecurityException(checked.reason)
        val root = rootFor(displayId) ?: throw IllegalStateException("No active window on display $displayId.")
        val nodes = JSONArray()
        val bounds = Rect()
        root.getBoundsInScreen(bounds)
        val trimmedQuery = query.trim()
        val budget = maxNodes.coerceIn(20, MAX_NODES_LIMIT)
        val snap = Snap(
            text = if (root.isPassword) "" else root.text?.toString().orEmpty(),
            cd = if (root.isPassword) "" else root.contentDescription?.toString().orEmpty(),
            vid = root.viewIdResourceName?.substringAfter('/').orEmpty(),
            cls = root.className?.toString().orEmpty(),
            clickable = root.isClickable,
            editable = root.isEditable,
            scrollable = root.isScrollable,
            password = root.isPassword,
            bounds = bounds,
        )
        activeScreenRect = if (bounds.width() > 0 && bounds.height() > 0) {
            Rect(0, 0, bounds.width(), bounds.height())
        } else {
            Rect(0, 0, resources.displayMetrics.widthPixels, resources.displayMetrics.heightPixels)
        }
        val snapshotBudget = intArrayOf(SNAPSHOT_LIMIT)
        for (index in 0 until root.childCount) {
            buildSnap(root.getChild(index), snap, 1, snapshotBudget)
        }
        markMatches(snap, trimmedQuery)
        emitNodes(snap, nodes, budget, trimmedQuery.isNotEmpty())
        return JSONObject().apply {
            put("package", root.packageName?.toString().orEmpty())
            put("displayId", displayId)
            put("window", JSONArray().put(bounds.left).put(bounds.top).put(bounds.width()).put(bounds.height()))
            put("nodes", nodes)
            put("paused", pausedByUser())
        }
    }

    /**
     * The root of the display being automated: the active window for the main
     * screen, or the focused window root of the (virtual) display via
     * [AccessibilityService.getWindowsOnAllDisplays] (API 30+).
     */
    private fun rootFor(displayId: Int): AccessibilityNodeInfo? {
        if (displayId == android.view.Display.DEFAULT_DISPLAY) return rootInActiveWindow
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        return try {
            val windows = windowsOnAllDisplays.get(displayId) ?: return null
            val focused = windows.firstOrNull { it.isFocused || it.isActive } ?: windows.firstOrNull()
            focused?.root
        } catch (t: Throwable) {
            null
        }
    }

    private class Snap(
        var text: String,
        var cd: String,
        val vid: String,
        val cls: String,
        val clickable: Boolean,
        val editable: Boolean,
        val scrollable: Boolean,
        val password: Boolean,
        val bounds: Rect,
    ) {
        val children = mutableListOf<Snap>()
        var hoisted: String = ""
        var absorbed: Snap? = null
        var subtreeMatch = false
    }

    private fun buildSnap(node: AccessibilityNodeInfo?, parent: Snap, depth: Int, budget: IntArray) {
        if (node == null || depth > MAX_DEPTH || budget[0] <= 0) return
        val bounds = Rect()
        node.getBoundsInScreen(bounds)
        if (!node.isVisibleToUser) return
        if (bounds.width() <= 0 || bounds.height() <= 0) return
        val screen = activeScreenRect
        if (!bounds.intersects(screen.left, screen.top, screen.right, screen.bottom)) return
        budget[0] -= 1
        val snap = Snap(
            text = if (node.isPassword) "" else node.text?.toString().orEmpty(),
            cd = if (node.isPassword) "" else node.contentDescription?.toString().orEmpty(),
            vid = node.viewIdResourceName?.substringAfter('/').orEmpty(),
            cls = node.className?.toString().orEmpty(),
            clickable = node.isClickable,
            editable = node.isEditable,
            scrollable = node.isScrollable,
            password = node.isPassword,
            bounds = bounds,
        )
        parent.children.add(snap)
        for (index in 0 until node.childCount) {
            buildSnap(node.getChild(index), snap, depth + 1, budget)
        }
    }

    /** Bounds of the display currently being snapshotted (main or virtual). */
    private var activeScreenRect: Rect = Rect(0, 0, 1080, 2400)

    private fun markMatches(snap: Snap, query: String) {
        if (query.isEmpty()) return
        val self = snap.text.contains(query, ignoreCase = true) ||
            snap.cd.contains(query, ignoreCase = true) ||
            snap.vid.contains(query, ignoreCase = true)
        var childMatch = false
        for (child in snap.children) {
            markMatches(child, query)
            if (child.subtreeMatch) childMatch = true
        }
        snap.subtreeMatch = self || childMatch
    }

    private fun emitNodes(snap: Snap, out: JSONArray, budget: Int, filtered: Boolean) {
        if (out.length() >= budget) return
        // Collapse child labels onto containers that have none of their own,
        // so icon+label buttons expose their label on the clickable node.
        if ((snap.clickable || snap.scrollable) && snap.text.isBlank() && snap.cd.isBlank()) {
            val (label, absorbed) = hoistChildLabel(snap)
            if (label.isNotBlank()) {
                snap.hoisted = label
                snap.absorbed = absorbed
            }
        }
        val interesting = snap.clickable || snap.editable || snap.scrollable || snap.password ||
            snap.text.isNotBlank() || snap.cd.isNotBlank() || snap.hoisted.isNotBlank()
        val keep = when {
            !filtered -> interesting
            snap.subtreeMatch && interesting -> true
            // Clickable ancestors of a match stay in the payload so the model
            // can still act on the matched child.
            snap.subtreeMatch && (snap.clickable || snap.scrollable) -> true
            else -> false
        }
        val absorbed = if (keep) snap.absorbed else null
        if (keep) {
            out.put(JSONObject().apply {
                put("bounds", JSONArray()
                    .put(snap.bounds.left).put(snap.bounds.top)
                    .put(snap.bounds.width()).put(snap.bounds.height()))
                if (!snap.password && snap.text.isNotBlank()) put("text", snap.text.take(160))
                if (!snap.password && snap.hoisted.isNotBlank()) put("text", snap.hoisted.take(160))
                if (!snap.password && snap.cd.isNotBlank()) put("cd", snap.cd.take(160))
                if (snap.vid.isNotBlank()) put("vid", snap.vid)
                if (snap.cls.isNotBlank()) put("cls", snap.cls.substringAfterLast('.'))
                if (snap.clickable || snap.editable) {
                    put("c", JSONArray()
                        .put(snap.bounds.centerX()).put(snap.bounds.centerY()))
                }
                if (snap.clickable) put("clickable", true)
                if (snap.editable) put("editable", true)
                if (snap.scrollable) put("scrollable", true)
                if (snap.password) put("password", true)
            })
        }
        for (child in snap.children) {
            if (child === absorbed) continue
            emitNodes(child, out, budget, filtered)
        }
    }

    /** First non-blank label in the subtree, preferring text over description. */
    private fun hoistChildLabel(snap: Snap): Pair<String, Snap?> {
        for (child in snap.children) {
            if (child.text.isNotBlank() || child.cd.isNotBlank()) {
                val label = if (child.text.isNotBlank()) child.text else child.cd
                val redundant = !child.clickable && !child.editable && !child.scrollable && child.children.isEmpty()
                return label to (if (redundant) child else null)
            }
            val deeper = hoistChildLabel(child)
            if (deeper.first.isNotBlank()) return deeper
        }
        return "" to null
    }

    // ------------------------------------------------------------- gestures

    @Volatile private var lastTapPoint: android.graphics.PointF? = null

    fun tap(x: Float, y: Float, maxSettleMs: Long = DEFAULT_SETTLE_MS, displayId: Int = android.view.Display.DEFAULT_DISPLAY): JSONObject {
        val point = clampToScreen(x, y, displayId) ?: throw IllegalArgumentException("Point ($x, $y) is off-screen.")
        lastTapPoint = point
        val checked = guard(needPasswordScan = true, displayId)
        if (checked.blocked) throw SecurityException(checked.reason)
        synchronized(gestureLock) {
            performTapStroke(point.x, point.y, "Tap", maxSettleMs, displayId)
        }
        return JSONObject().put("tapped", JSONArray().put(point.x.toInt()).put(point.y.toInt()))
    }

    /** Resolves a node by text/contentDescription/viewId and taps its center. */
    fun tapSelector(text: String, viewId: String, maxSettleMs: Long = DEFAULT_SETTLE_MS, displayId: Int = android.view.Display.DEFAULT_DISPLAY): JSONObject {
        val checked = guard(needPasswordScan = true, displayId)
        if (checked.blocked) throw SecurityException(checked.reason)
        val root = rootFor(displayId) ?: throw IllegalStateException("No active window on display $displayId.")
        val node = findBySelector(root, text, viewId, 0)
            ?: throw IllegalArgumentException("No on-screen node matches text=${JSONQuote(text)} viewId=${JSONQuote(viewId)}")
        return clickResolvedNode(node, "Tap", maxSettleMs, text, displayId)
    }

    /**
     * Clicks a resolved node. A matched node that is not itself clickable
     * (e.g. a TextView inside a card) walks up to four ancestors to find the
     * clickable container and uses its bounds. Native clickable views take
     * the ACTION_CLICK fast path; everything else gets a dispatchGesture
     * stroke. Both paths run the visual cursor glide + ripple + glow surge.
     */
    private fun clickResolvedNode(
        node: AccessibilityNodeInfo,
        label: String,
        maxSettleMs: Long,
        matchedText: String = "",
        displayId: Int = android.view.Display.DEFAULT_DISPLAY,
    ): JSONObject {
        var target = node
        var hops = 0
        while (!target.isClickable && hops < 4) {
            val parent = target.parent ?: break
            target = parent
            hops++
        }
        val useNode = if (target.isClickable) target else node
        val bounds = Rect()
        useNode.getBoundsInScreen(bounds)
        val screen = displayBounds(displayId)
        if (bounds.width() <= 0 || bounds.height() <= 0 || !bounds.intersects(0, 0, screen.x, screen.y)) {
            throw IllegalArgumentException("Node ${JSONQuote(matchedText)} is off-screen (bounds $bounds); scroll it into view first.")
        }
        val cx = bounds.exactCenterX()
        val cy = bounds.exactCenterY()
        val className = useNode.className?.toString().orEmpty()
        val fastClick = displayId == android.view.Display.DEFAULT_DISPLAY &&
            useNode.isClickable && className.startsWith("android.")
        synchronized(gestureLock) {
            if (fastClick) {
                performFastClick(useNode, cx, cy, label, maxSettleMs)
            } else {
                performTapStroke(cx, cy, label, maxSettleMs, displayId)
            }
        }
        return JSONObject()
            .put("tapped", JSONArray().put(bounds.centerX()).put(bounds.centerY()))
            .put("text", node.text?.toString() ?: matchedText)
            .put("via", if (fastClick) "action-click" else "gesture")
    }

    /**
     * Cursor glide -> ripple -> dispatchGesture stroke -> UI settle. Blocks
     * the caller (a worker thread) until the gesture callback fires and the
     * screen quiets. All view work hops to the main Looper; the caller must
     * be a worker thread.
     */
    private fun performTapStroke(x: Float, y: Float, label: String, maxSettleMs: Long, displayId: Int = android.view.Display.DEFAULT_DISPLAY): Boolean {
        val point = clampToScreen(x, y, displayId) ?: return false
        handler.post {
            val overlay = this.overlay
            overlay?.showCursor(point.x, point.y, label)
            overlay?.pulse()
        }
        Thread.sleep(GLIDE_MS)
        handler.post { overlay?.tapRipple(point.x, point.y) }
        val ok = dispatchGestureSync(buildTapStroke(point.x, point.y, displayId))
        if (!ok && displayId != android.view.Display.DEFAULT_DISPLAY) {
            // Accessibility may not be bound to the virtual display yet: the
            // shell-hosted daemon injects instead.
            return shellTap(point.x, point.y, displayId)
        }
        awaitUiSettle(maxSettleMs)
        touchActivity()
        return ok
    }

    /** ACTION_CLICK fast path with the same visual choreography as a stroke. */
    private fun performFastClick(node: AccessibilityNodeInfo, x: Float, y: Float, label: String, maxSettleMs: Long): Boolean {
        val point = clampToScreen(x, y, android.view.Display.DEFAULT_DISPLAY) ?: return false
        handler.post {
            val overlay = this.overlay
            overlay?.showCursor(point.x, point.y, label)
            overlay?.pulse()
        }
        Thread.sleep(GLIDE_MS)
        handler.post { overlay?.tapRipple(point.x, point.y) }
        val clicked = try {
            node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        } catch (t: Throwable) {
            false
        }
        if (!clicked) {
            // The fast path was refused: fall back to the physical stroke.
            dispatchGestureSync(tapStroke(point.x, point.y))
        }
        awaitUiSettle(maxSettleMs)
        touchActivity()
        return clicked
    }

    /** Shell-daemon input fallback for virtual displays. */
    private fun shellTap(x: Float, y: Float, displayId: Int): Boolean {
        return try {
            val reply = ShellDisplayClient.command(applicationContext, "tap ${x.toInt()} ${y.toInt()}", 5_000)
            reply.startsWith("OK")
        } catch (t: Throwable) {
            false
        }
    }

    /**
     * Dispatches on the main Looper and waits on the CALLER's (worker)
     * thread until the gesture completes. The callback is delivered on the
     * main Looper too, so the wait must never happen there.
     */
    private fun dispatchGestureSync(gesture: GestureDescription): Boolean {
        val future = CompletableFuture<Boolean>()
        handler.post {
            val dispatched = try {
                dispatchGesture(
                    gesture,
                    object : GestureResultCallback() {
                        override fun onCompleted(gestureDescription: GestureDescription?) {
                            future.complete(true)
                        }

                        override fun onCancelled(gestureDescription: GestureDescription?) {
                            future.complete(false)
                        }
                    },
                    null,
                )
            } catch (t: Throwable) {
                Log.w(TAG, "dispatchGesture failed", t)
                false
            }
            // dispatchGesture returns false when the gesture never started
            // (service not connected); the callback never fires in that case.
            if (!dispatched) future.complete(false)
        }
        return try {
            future.get(10, TimeUnit.SECONDS)
        } catch (t: Throwable) {
            future.cancel(true)
            false
        }
    }

    /**
     * Waits event-driven for the UI to quiet down: TYPE_WINDOW_STATE_CHANGED /
     * TYPE_WINDOW_CONTENT_CHANGED / TYPE_VIEW_SCROLLED silent for
     * [SETTLE_QUIET_MS], bounded at [maxSettleMs] after the gesture.
     */
    private fun awaitUiSettle(maxSettleMs: Long) {
        val gestureDoneAt = System.currentTimeMillis()
        val deadline = gestureDoneAt + maxSettleMs.coerceIn(120, 4_000)
        while (true) {
            val now = System.currentTimeMillis()
            val quietSince = maxOf(gestureDoneAt, lastUiEventAt)
            if (now - quietSince >= SETTLE_QUIET_MS) return
            if (now >= deadline) return
            try {
                Thread.sleep(15)
            } catch (_: InterruptedException) {
                return
            }
        }
    }

    private fun findBySelector(node: AccessibilityNodeInfo?, text: String, viewId: String, depth: Int): AccessibilityNodeInfo? {
        if (node == null || depth > MAX_DEPTH) return null
        val nodeText = if (node.isPassword) "" else node.text?.toString().orEmpty()
        val nodeDesc = if (node.isPassword) "" else node.contentDescription?.toString().orEmpty()
        val nodeVid = node.viewIdResourceName?.substringAfter('/').orEmpty()
        if (viewId.isNotBlank() && nodeVid == viewId) return node
        if (text.isNotBlank() && (nodeText.contains(text, ignoreCase = true) || nodeDesc.contains(text, ignoreCase = true))) return node
        for (index in 0 until node.childCount) {
            val found = findBySelector(node.getChild(index), text, viewId, depth + 1)
            if (found != null) return found
        }
        return null
    }

    private fun JSONQuote(value: String): String = org.json.JSONObject.quote(value)

    fun longPress(x: Float, y: Float, durationMs: Long, maxSettleMs: Long = DEFAULT_SETTLE_MS, displayId: Int = android.view.Display.DEFAULT_DISPLAY): JSONObject {
        val point = clampToScreen(x, y, displayId) ?: throw IllegalArgumentException("Point ($x, $y) is off-screen.")
        val checked = guard(needPasswordScan = true, displayId)
        if (checked.blocked) throw SecurityException(checked.reason)
        val duration = durationMs.coerceIn(400, 8_000)
        synchronized(gestureLock) {
            handler.post {
                val overlay = this.overlay
                overlay?.showCursor(point.x, point.y, "Hold")
                overlay?.pulse()
            }
            Thread.sleep(GLIDE_MS)
            handler.post { overlay?.tapRipple(point.x, point.y, longPress = true) }
            dispatchGestureSync(buildGesture(
                GestureDescription.StrokeDescription(tapPath(point.x, point.y), 0, duration),
                displayId,
            ))
            awaitUiSettle(maxSettleMs)
            touchActivity()
        }
        return JSONObject().put("held", JSONArray().put(point.x.toInt()).put(point.y.toInt())).put("durationMs", duration)
    }

    fun swipe(
        x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long,
        maxSettleMs: Long = DEFAULT_SETTLE_MS,
        displayId: Int = android.view.Display.DEFAULT_DISPLAY,
    ): JSONObject {
        val from = clampToScreen(x1, y1, displayId) ?: throw IllegalArgumentException("Start ($x1, $y1) is off-screen.")
        val to = clampToScreen(x2, y2, displayId) ?: throw IllegalArgumentException("End ($x2, $y2) is off-screen.")
        val checked = guard(needPasswordScan = true, displayId)
        if (checked.blocked) throw SecurityException(checked.reason)
        val duration = durationMs.coerceIn(120, 10_000)
        val path = Path()
        path.moveTo(from.x, from.y)
        path.lineTo(to.x, to.y)
        synchronized(gestureLock) {
            handler.post {
                val overlay = this.overlay
                overlay?.showCursor(from.x, from.y, "Swipe")
                overlay?.pulse()
            }
            Thread.sleep(GLIDE_MS)
            handler.post {
                val overlay = this.overlay
                overlay?.swipeTrail(from.x, from.y, to.x, to.y)
                overlay?.showCursor(to.x, to.y, "Swipe")
            }
            val dispatched = dispatchGestureSync(buildGesture(
                GestureDescription.StrokeDescription(path, 0, duration),
                displayId,
            ))
            if (!dispatched && displayId != android.view.Display.DEFAULT_DISPLAY) {
                // Shell-daemon swipe fallback for the virtual display.
                try {
                    ShellDisplayClient.command(
                        applicationContext,
                        "swipe ${from.x.toInt()} ${from.y.toInt()} ${to.x.toInt()} ${to.y.toInt()} $duration",
                        10_000,
                    )
                } catch (t: Throwable) {
                }
            }
            awaitUiSettle(maxSettleMs)
            touchActivity()
        }
        return JSONObject()
            .put("swiped", JSONArray().put(from.x.toInt()).put(from.y.toInt()).put(to.x.toInt()).put(to.y.toInt()))
            .put("durationMs", duration)
    }

    fun typeText(text: String, maxSettleMs: Long = DEFAULT_SETTLE_MS, displayId: Int = android.view.Display.DEFAULT_DISPLAY): JSONObject {
        val checked = guard(needPasswordScan = true, displayId)
        if (checked.blocked) throw SecurityException(checked.reason)
        val root = rootFor(displayId) ?: throw IllegalStateException("No active window on display $displayId.")
        // Target priority: the editable node under the last tapped point (the
        // way a person would focus a field), then the a11y input focus, then
        // the first editable node.
        val target = (lastTapPoint?.let { point -> findEditableAt(root, point.x, point.y, 0) }
            ?: root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { it.isEditable }
            ?: findEditable(root, 0))
            ?: throw IllegalStateException("No editable field focused.")
        val bounds = Rect()
        target.getBoundsInScreen(bounds)
        overlay?.let { controller -> handler.post { controller.showCursor(bounds.exactCenterX(), bounds.exactCenterY(), "Input") } }

        var result: JSONObject
        synchronized(gestureLock) {
            // Path 1: ACTION_SET_TEXT (native fields honour it).
            val arguments = android.os.Bundle()
            arguments.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
            var ok = target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, arguments)
            var via = "set-text"
            target.refresh()
            if (!ok || !fieldTextIs(target, text)) {
                // Path 2: paste through the clipboard — the only route that fires
                // the input events WebView/React fields need to update their state.
                try {
                    val clipboard = getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager
                    clipboard.setPrimaryClip(android.content.ClipData.newPlainText("OpenMausBot", text))
                    ok = target.performAction(AccessibilityNodeInfo.ACTION_PASTE)
                    via = "paste"
                } catch (t: Throwable) {
                    ok = false
                    via = "paste-failed: ${t.message}"
                }
            }
            if (!ok) throw IllegalStateException("The focused field refused text (set-text and paste both failed).")
            awaitUiSettle(maxSettleMs)
            touchActivity()
            overlay?.pulse()
            result = JSONObject().put("typed", text.length).put("via", via).put("field", target.viewIdResourceName ?: "")
        }
        return result
    }

    private fun fieldTextIs(node: AccessibilityNodeInfo?, text: String): Boolean {
        val current = node?.text?.toString().orEmpty()
        return current == text
    }

    private fun findEditable(node: AccessibilityNodeInfo?, depth: Int): AccessibilityNodeInfo? {
        if (node == null || depth > 14) return null
        if (node.isEditable) return node
        for (index in 0 until node.childCount) {
            val found = findEditable(node.getChild(index), depth + 1)
            if (found != null) return found
        }
        return null
    }

    /** The editable node whose on-screen bounds contain (x, y) — the field a person would have focused. */
    private fun findEditableAt(node: AccessibilityNodeInfo?, x: Float, y: Float, depth: Int): AccessibilityNodeInfo? {
        if (node == null || depth > 22) return null
        if (node.isEditable) {
            val bounds = Rect()
            node.getBoundsInScreen(bounds)
            if (bounds.width() > 0 && bounds.height() > 0 && bounds.contains(x.toInt(), y.toInt())) return node
        }
        for (index in 0 until node.childCount) {
            val found = findEditableAt(node.getChild(index), x, y, depth + 1)
            if (found != null) return found
        }
        return null
    }

    fun global(action: String, maxSettleMs: Long = DEFAULT_SETTLE_MS, displayId: Int = android.view.Display.DEFAULT_DISPLAY): JSONObject {
        val checked = guard(needPasswordScan = true, displayId)
        if (checked.blocked) throw SecurityException(checked.reason)
        val onMain = displayId == android.view.Display.DEFAULT_DISPLAY
        var done = false
        when (action) {
            "back" -> if (onMain) done = performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> if (onMain) done = performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> if (onMain) done = performGlobalAction(GLOBAL_ACTION_RECENTS)
            "notifications" -> if (onMain) done = performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
            else -> throw IllegalArgumentException("Unknown global action: $action")
        }
        if (!onMain) {
            // Virtual displays: inject the equivalent keyevent through the
            // shell-hosted daemon (BACK=4, HOME=3, RECENTS=187).
            val keyCode = when (action) {
                "back" -> 4
                "home" -> 3
                "recents" -> 187
                else -> null
            }
            if (keyCode != null) {
                done = try {
                    ShellDisplayClient.command(applicationContext, "key $keyCode", 5_000).startsWith("OK")
                } catch (t: Throwable) {
                    false
                }
            }
        }
        touchActivity()
        overlay?.pulse()
        awaitUiSettle(maxSettleMs)
        return JSONObject().put("action", action).put("done", done)
    }

    fun launchApp(packageName: String, appName: String, maxSettleMs: Long = 1_200, displayId: Int = android.view.Display.DEFAULT_DISPLAY): JSONObject {
        // Launching is not input on the current screen, but it still must not
        // happen while paused or with an unknown task state.
        val checked = guard(needPasswordScan = false, displayId, checkScreen = false)
        if (checked.blocked) throw SecurityException(checked.reason)
        val target = when {
            packageName.isNotBlank() -> packageName.trim()
            appName.isNotBlank() -> resolveAppByName(appName)
            else -> throw IllegalArgumentException("packageName or appName is required.")
        }
        if (!AutomationPolicy.validPackageName(target)) {
            throw IllegalArgumentException("Invalid package name: $target")
        }
        if (packageManager.getLaunchIntentForPackage(target) == null) {
            throw IllegalArgumentException("No launchable app: $target")
        }
        val onMain = displayId == android.view.Display.DEFAULT_DISPLAY
        if (onMain) {
            val intent = packageManager.getLaunchIntentForPackage(target)
                ?: throw IllegalArgumentException("No launchable app: $target")
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
        } else {
            // Open the app ON the virtual display via the shell daemon
            // (am start --display <id>), leaving the main screen untouched.
            val reply = try {
                ShellDisplayClient.command(applicationContext, "launch $target", 20_000)
            } catch (t: Throwable) {
                throw IllegalStateException("Virtual display launch failed: ${t.message}")
            }
            if (!reply.startsWith("OK")) throw IllegalStateException(reply)
        }
        touchActivity()
        overlay?.pulse()
        // The new activity's TYPE_WINDOW_STATE_CHANGED settles the wait early.
        awaitUiSettle(maxSettleMs)
        return JSONObject().put("launched", target).put("displayId", displayId)
    }

    private fun resolveAppByName(name: String): String {
        val query = name.trim().lowercase()
        val launchables = packageManager.queryIntentActivities(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER),
            0,
        )
        for (info in launchables) {
            val pkg = info.activityInfo.packageName
            val label = try {
                info.loadLabel(packageManager).toString()
            } catch (_: Throwable) {
                ""
            }
            // Localized/Chinese labels ("拼多多") and package fragments
            // ("pinduoduo", "xunmeng") both resolve; matching is a trimmed,
            // case-insensitive contains over label and package.
            if (label.isNotBlank() && label.lowercase().contains(query)) return pkg
            if (pkg.lowercase().contains(query)) return pkg
        }
        throw IllegalArgumentException("No installed app matches: $name")
    }

    // -------------------------------------------------- m11 compound tools

    /**
     * Scrolls with smooth swipes until a node matching text/viewId appears
     * (or the viewport stops changing twice). Optionally taps the match.
     */
    fun scrollFind(args: JSONObject): JSONObject {
        val text = args.optString("text").trim()
        val viewId = args.optString("viewId").trim()
        if (text.isEmpty() && viewId.isEmpty()) throw IllegalArgumentException("text or viewId is required.")
        val direction = args.optString("direction", "down").trim().ifBlank { "down" }
        if (direction != "down" && direction != "up") throw IllegalArgumentException("direction must be \"down\" or \"up\".")
        val maxScrolls = args.optInt("maxScrolls", 5).coerceIn(1, 12)
        val tapAfter = args.optBoolean("tap", false)
        val displayId = args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY)

        var scrolls = 0
        var match: AccessibilityNodeInfo? = findSelectorNode(text, viewId, displayId)
        var signature = viewportSignature(displayId)
        var stalls = 0
        while (match == null && scrolls < maxScrolls && stalls < 2) {
            scrollViewport(direction, displayId)
            scrolls++
            touchActivity()
            match = findSelectorNode(text, viewId, displayId)
            if (match != null) break
            val next = viewportSignature(displayId)
            if (next == signature) stalls += 1 else {
                stalls = 0
                signature = next
            }
        }

        var tapped = false
        var matchInfo: JSONObject = JSONObject()
        if (match != null) {
            val bounds = Rect()
            match.getBoundsInScreen(bounds)
            matchInfo = JSONObject()
                .put("text", match.text?.toString() ?: "")
                .put("cd", match.contentDescription?.toString() ?: "")
                .put("vid", match.viewIdResourceName?.substringAfter('/') ?: "")
                .put("bounds", JSONArray()
                    .put(bounds.left).put(bounds.top).put(bounds.width()).put(bounds.height()))
            if (tapAfter) {
                clickResolvedNode(match, "Tap", DEFAULT_SETTLE_MS, text, displayId)
                tapped = true
            }
        }
        return JSONObject()
            .put("found", match != null)
            .put("scrolls", scrolls)
            .put("tapped", tapped)
            .put("match", matchInfo)
    }

    private fun findSelectorNode(text: String, viewId: String, displayId: Int = android.view.Display.DEFAULT_DISPLAY): AccessibilityNodeInfo? {
        val root = rootFor(displayId) ?: return null
        return findBySelector(root, text, viewId, 0)
    }

    /** One smooth scroll swipe: "down" = finger up (content moves up). */
    private fun scrollViewport(direction: String, displayId: Int = android.view.Display.DEFAULT_DISPLAY) {
        val bounds = displayBounds(displayId)
        val cx = bounds.x / 2f
        val top = bounds.y * 0.72f
        val bottom = bounds.y * 0.30f
        if (direction == "down") swipe(cx, top, cx, bottom, SWIPE_SCROLL_MS, displayId = displayId)
        else swipe(cx, bottom, cx, top, SWIPE_SCROLL_MS, displayId = displayId)
    }

    /**
     * Cheap viewport fingerprint (child count, root bounds, sampled visible
     * texts) — two identical fingerprints in a row means the scroll hit the end.
     */
    private fun viewportSignature(displayId: Int = android.view.Display.DEFAULT_DISPLAY): String {
        val root = rootFor(displayId) ?: return "no-window"
        val sb = StringBuilder()
        val bounds = Rect()
        root.getBoundsInScreen(bounds)
        sb.append(root.childCount).append(':')
            .append(bounds.width()).append('x').append(bounds.height())
        sampleTexts(root, sb, 0)
        return sb.toString()
    }

    private fun sampleTexts(node: AccessibilityNodeInfo?, sb: StringBuilder, depth: Int) {
        if (node == null || depth > 12 || sb.length > 600) return
        val text = node.text
        if (text != null && text.isNotBlank()) sb.append('#').append(text)
        for (index in 0 until node.childCount) {
            sampleTexts(node.getChild(index), sb, depth + 1)
            if (sb.length > 600) return
        }
    }

    /**
     * Waits (event-driven) until a selector appears/disappears or the
     * foreground package changes. Wakes on every window/content/scroll event
     * instead of fixed polling.
     */
    fun uiWait(args: JSONObject): JSONObject {
        val text = args.optString("text").trim()
        val viewId = args.optString("viewId").trim()
        val packageName = args.optString("packageName").trim()
        if (packageName.isNotEmpty() && !AutomationPolicy.validPackageName(packageName)) {
            throw IllegalArgumentException("Invalid package name: $packageName")
        }
        if (text.isEmpty() && viewId.isEmpty() && packageName.isEmpty()) {
            throw IllegalArgumentException("text, viewId or packageName is required.")
        }
        val gone = args.optBoolean("gone", false)
        val timeoutMs = args.optLong("timeoutMs", 5_000).coerceIn(300, 15_000)
        val displayId = args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY)
        val startedAt = System.currentTimeMillis()
        var matched = waitPredicate(text, viewId, packageName, gone, displayId)
        var serial = uiEventSerial
        while (!matched && System.currentTimeMillis() - startedAt < timeoutMs) {
            if (pausedByUser()) throw SecurityException("blocked_by_safety_policy: paused")
            val checked = guard(needPasswordScan = false, displayId)
            if (checked.blocked) throw SecurityException(checked.reason)
            touchActivity()
            synchronized(uiEventGate) {
                if (uiEventSerial == serial) {
                    try {
                        uiEventGate.wait(150)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                    }
                }
                serial = uiEventSerial
            }
            matched = waitPredicate(text, viewId, packageName, gone, displayId)
        }
        return JSONObject()
            .put("matched", matched)
            .put("displayId", displayId)
            .put("elapsedMs", System.currentTimeMillis() - startedAt)
    }

    private fun waitPredicate(
        text: String,
        viewId: String,
        packageName: String,
        gone: Boolean,
        displayId: Int = android.view.Display.DEFAULT_DISPLAY,
    ): Boolean {
        val root = rootFor(displayId) ?: return false
        if (packageName.isNotBlank() && root.packageName?.toString().orEmpty() != packageName) return false
        if (text.isBlank() && viewId.isBlank()) return true
        val found = findBySelector(root, text, viewId, 0) != null
        return if (gone) !found else found
    }

    /**
     * Runs up to 12 deterministic phone steps in a single call, keeping the
     * Apple Intelligence glow continuously lit and reporting progress.
     */
    fun runSequence(args: JSONObject): JSONObject {
        val steps = args.optJSONArray("steps") ?: throw IllegalArgumentException("steps array is required.")
        if (steps.length() == 0) throw IllegalArgumentException("steps cannot be empty.")
        if (steps.length() > MAX_SEQUENCE_STEPS) throw IllegalArgumentException("At most $MAX_SEQUENCE_STEPS steps per sequence.")
        val stopOnError = args.optBoolean("stopOnError", true)

        val results = JSONArray()
        var completed = 0
        var stoppedReason = ""
        val defaultDisplayId = args.optInt("displayId", android.view.Display.DEFAULT_DISPLAY)
        for (index in 0 until steps.length()) {
            val step = steps.optJSONObject(index) ?: continue
            if (pausedByUser()) {
                stoppedReason = "paused"
                break
            }
            val checked = guard(needPasswordScan = false, step.optInt("displayId", defaultDisplayId))
            if (checked.blocked) {
                stoppedReason = checked.reason
                break
            }
            touchActivity()
            val optional = step.optBoolean("optional", false)
            try {
                val stepResult = executeStep(step, defaultDisplayId)
                results.put(stepResult)
                completed += 1
                val percent = ((index + 1) * 100) / steps.length()
                val tracker = AgentTaskTracker.current()
                if (tracker.state == AgentTaskTracker.State.IDLE) {
                    AgentTaskTracker.update(
                        state = AgentTaskTracker.State.OPERATING_PHONE,
                        title = "Operating the phone",
                        progress = percent,
                    )
                } else {
                    AgentTaskTracker.update(progress = percent)
                }
            } catch (t: Throwable) {
                val failure = JSONObject()
                    .put("ok", false)
                    .put("error", t.message ?: t.javaClass.simpleName)
                if (optional) {
                    failure.put("skipped", true)
                    results.put(failure)
                    completed += 1
                    continue
                }
                results.put(failure)
                if (stopOnError) {
                    stoppedReason = "error at step ${index + 1}: ${t.message ?: t.javaClass.simpleName}"
                    break
                }
            }
        }
        val out = JSONObject()
            .put("completedSteps", completed)
            .put("totalSteps", steps.length())
            .put("results", results)
        if (stoppedReason.isNotBlank()) out.put("stoppedReason", stoppedReason)
        // The sequence is over: the cursor arrow + pill fade away shortly
        // instead of parking on-screen for the full idle window.
        handler.post { overlay?.fadeCursorSoon(250L) }
        return out
    }

    private fun executeStep(step: JSONObject, defaultDisplayId: Int): JSONObject {
        val displayId = step.optInt("displayId", defaultDisplayId)
        return when (val action = step.optString("action")) {
            "launch" -> launchApp(step.optString("packageName"), step.optString("appName"), displayId = displayId)
            "wait" -> uiWait(JSONObject(step.toString()).put("displayId", displayId))
            "tap" -> {
                val text = step.optString("text").trim()
                val viewId = step.optString("viewId").trim()
                if (text.isNotBlank() || viewId.isNotBlank()) {
                    tapSelector(text, viewId, displayId = displayId)
                } else {
                    tap(
                        step.optDouble("x", 0.0).toFloat(),
                        step.optDouble("y", 0.0).toFloat(),
                        displayId = displayId,
                    )
                }
            }
            "long_press" -> longPress(
                step.optDouble("x", 0.0).toFloat(),
                step.optDouble("y", 0.0).toFloat(),
                step.optLong("durationMs", 600),
                displayId = displayId,
            )
            "swipe" -> swipe(
                step.optDouble("x1", 0.0).toFloat(), step.optDouble("y1", 0.0).toFloat(),
                step.optDouble("x2", 0.0).toFloat(), step.optDouble("y2", 0.0).toFloat(),
                step.optLong("durationMs", 400),
                displayId = displayId,
            )
            "scroll_find" -> scrollFind(JSONObject(step.toString()).put("displayId", displayId))
            "type" -> typeText(step.optString("text"), displayId = displayId)
            "global" -> global(step.optString("action"), displayId = displayId)
            "sleep" -> {
                Thread.sleep(step.optLong("ms", 300).coerceIn(50, 5_000))
                touchActivity()
                JSONObject().put("slept", true)
            }
            else -> throw IllegalArgumentException("Unknown step action: $action")
        }
    }

    // ------------------------------------------------------- glow lifecycle

    /** Keeps the Apple Intelligence glow lit for another ~1800ms window. */
    private fun touchActivity() {
        overlay?.touchActivity()
    }

    // ------------------------------------------------------------- plumbing

    /** Clamps a point to the target display; null when entirely off-screen. */
    private fun clampToScreen(x: Float, y: Float, displayId: Int = android.view.Display.DEFAULT_DISPLAY): android.graphics.PointF? {
        val bounds = displayBounds(displayId)
        val maxX = bounds.x.toFloat()
        val maxY = bounds.y.toFloat()
        if (x < 0f || y < 0f || x > maxX || y > maxY) return null
        // Keep the stroke 1px inside the edge: StrokeDescription rejects paths
        // touching negative space, and a 0-width path at the exact edge can
        // round to nothing.
        val safeX = x.coerceIn(1f, maxX - 1f)
        val safeY = y.coerceIn(1f, maxY - 1f)
        return android.graphics.PointF(safeX, safeY)
    }

    /** Pixel size of the display being automated (virtual displays use the daemon's state). */
    private fun displayBounds(displayId: Int): android.graphics.Point {
        if (displayId == android.view.Display.DEFAULT_DISPLAY) {
            return android.graphics.Point(
                resources.displayMetrics.widthPixels,
                resources.displayMetrics.heightPixels,
            )
        }
        return try {
            val state = ShellDisplayClient.readState(applicationContext)
            android.graphics.Point(
                state?.optInt("width", 720) ?: 720,
                state?.optInt("height", 1280) ?: 1280,
            )
        } catch (t: Throwable) {
            android.graphics.Point(720, 1280)
        }
    }

    private fun tapPath(x: Float, y: Float): Path {
        val path = Path()
        path.moveTo(x, y)
        path.lineTo(x + 0.4f, y + 0.4f)
        return path
    }

    private fun tapStroke(x: Float, y: Float): GestureDescription = buildTapStroke(x, y, android.view.Display.DEFAULT_DISPLAY)

    private fun buildTapStroke(x: Float, y: Float, displayId: Int): GestureDescription =
        buildGesture(GestureDescription.StrokeDescription(tapPath(x, y), 0, TAP_STROKE_MS), displayId)

    /** Adds the target display to the gesture (API 30+) for virtual displays. */
    private fun buildGesture(stroke: GestureDescription.StrokeDescription, displayId: Int): GestureDescription {
        val builder = GestureDescription.Builder().addStroke(stroke)
        if (displayId != android.view.Display.DEFAULT_DISPLAY && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                builder.setDisplayId(displayId)
            } catch (t: Throwable) {
                // setDisplayId can refuse for untrusted displays; the shell
                // daemon's input injection is the fallback.
            }
        }
        return builder.build()
    }

    companion object {
        private const val TAG = "OMB-A11y"
        private const val MAX_DEPTH = 26
        private const val SNAPSHOT_LIMIT = 620
        private const val MAX_NODES_LIMIT = 260
        private const val DEFAULT_MAX_NODES = 160
        private const val MAX_SEQUENCE_STEPS = 12

        /** Fast cursor glide budget (the spring settles in ~95-125ms). */
        private const val GLIDE_MS = 110L
        private const val TAP_STROKE_MS = 35L
        private const val SWIPE_SCROLL_MS = 240L

        /** Post-gesture quiet window before the UI counts as settled. */
        private const val SETTLE_QUIET_MS = 150L
        private const val DEFAULT_SETTLE_MS = 450L

        @Volatile private var instance: MausBotAccessibilityService? = null

        fun running(): Boolean = instance != null

        fun instance(): MausBotAccessibilityService? = instance

        /**
         * Screens the AI must never inspect or touch. Package prefixes cover
         * the system permission dialogs, ColorOS's own security center and
         * installers; keywords catch banking/payment apps generically.
         */
        private val SENSITIVE_PACKAGES = listOf(
            "com.android.permissioncontroller",
            "com.google.android.permissioncontroller",
            "com.oplus.securitypermission",
            "com.coloros.safecenter",
            "com.coloros.securitypermission",
            "com.oppo.safe",
            "com.google.android.packageinstaller",
            "com.android.packageinstaller",
            "com.android.systemui", // lock screen / keyguard
            "com.android.settings.password",
        )

        private val SENSITIVE_KEYWORDS = listOf(
            "bank", "wallet", "payment", "authenticator", "keyguard", "credential",
        )
    }
}
