package com.openmausbot.android

import android.content.Intent
import android.app.AlertDialog
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.WindowCompat
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * A native, in-app Control Center for the phone: harness health, the three
 * built-in agents, workspace storage, live logs, diagnostics, restart, and the
 * two Android settings that decide whether a background harness survives.
 */
class ControlCenterActivity : ComponentActivity() {

    private lateinit var statusView: TextView
    private lateinit var agentsView: TextView
    private lateinit var workspaceView: TextView
    private lateinit var logView: TextView
    private lateinit var logScroll: ScrollView
    private lateinit var safetyView: TextView
    private lateinit var btnSaf: Button
    private lateinit var btnAllFiles: Button
    private lateinit var btnAccessibility: Button
    private lateinit var btnNotifications: Button
    private lateinit var swSafWrite: Switch
    private lateinit var vdisplayView: TextView
    private lateinit var autoReconnectSwitch: Switch
    private var showingServerLog = true
    private var refreshing = false

    private val safFolderLauncher = registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri == null) return@registerForActivityResult
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (_: Throwable) {
        }
        val policy = SafetyPolicy.get(this)
        policy.refreshAllFiles()
        policy.addSafGrant(uri.toString())
        Toast.makeText(this, "Folder granted to the organizer", Toast.LENGTH_SHORT).show()
        refreshSafety()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.statusBarColor = Color.rgb(20, 20, 20)
        window.navigationBarColor = Color.rgb(20, 20, 20)
        setContentView(build())

        findViewById<Button>(id_btn_server_log).setOnClickListener {
            showingServerLog = true
            refreshLog()
        }
        findViewById<Button>(id_btn_harness_log).setOnClickListener {
            showingServerLog = false
            refreshLog()
        }
        findViewById<Button>(id_btn_refresh).setOnClickListener { refreshAll() }
        findViewById<Button>(id_btn_import).setOnClickListener { importFiles() }
        findViewById<Button>(id_btn_export).setOnClickListener { exportDiagnostics() }
        findViewById<Button>(id_btn_restart).setOnClickListener {
            HarnessService.restart(this)
            Toast.makeText(this, "Restarting the harness…", Toast.LENGTH_SHORT).show()
            statusView.postDelayed({ refreshAll() }, 800)
        }
        findViewById<Button>(id_btn_settings).setOnClickListener { openAppSettings() }
        findViewById<Button>(id_btn_battery).setOnClickListener { requestIgnoreBatteryOptimizations() }
        findViewById<Switch>(id_sw_keep_awake).apply {
            isChecked = window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0
            setOnCheckedChangeListener { _, checked ->
                if (checked) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                getSharedPreferences(UI_PREFS, MODE_PRIVATE).edit().putBoolean(PREF_KEEP_AWAKE, checked).apply()
            }
        }
        if (getSharedPreferences(UI_PREFS, MODE_PRIVATE).getBoolean(PREF_KEEP_AWAKE, false)) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    override fun onResume() {
        super.onResume()
        refreshAll()
        refreshSafety()
        refreshVdisplayStatus()
    }

    // --------------------------------------------------- m9 safety section

    private fun refreshSafety() {
        val policy = SafetyPolicy.get(this)
        policy.refreshAllFiles()
        policy.refreshMediaRead()
        val notifications = NotificationHelper.notificationsAllowed(this)
        val a11yEnabled = MausBotAccessibilityService.running() || accessibilityEnabledInSettings()
        val grants = policy.safGrantsList()
        safetyView.text = buildString {
            appendLine("Workspace    always writable")
            appendLine("SAF folders  ${if (grants.isEmpty()) "none granted" else "${grants.size} granted"}")
            for (grant in grants.take(3)) appendLine("  · ${policy.safUriToDir(grant) ?: grant.take(60)}")
            appendLine("Media read   ${policy.mediaGrants.labels().joinToString(" · ").ifEmpty { "none" }}")
            appendLine("All-Files    ${if (policy.allFilesEnabled) "ON" else "off"}")
            appendLine("Write mode   ${policy.outsideMode.wire}")
            appendLine()
            appendLine("Phone control  ${if (a11yEnabled) "ENABLED" else "off"}")
            appendLine("Live Updates   ${if (notifications) "allowed" else "notifications blocked"}")
            append("Deny-list      system, other apps, credentials")
        }
        swSafWrite.isChecked = policy.outsideMode == SafetyPolicy.Mode.ALLOW_AUTHORIZED
        btnAllFiles.text = if (policy.allFilesEnabled) {
            "All-Files access: ON (manage in system settings)"
        } else {
            "All-Files access (system settings)"
        }
        btnAccessibility.text = if (a11yEnabled) {
            "Accessibility Phone Control: ON (system settings)"
        } else {
            "Enable Accessibility Phone Control"
        }
    }

    private fun accessibilityEnabledInSettings(): Boolean {
        return try {
            val enabled = Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES).orEmpty()
            enabled.split(':').any { it.contains("$packageName/.MausBotAccessibilityService") || it.contains("$packageName/com.openmausbot.android.MausBotAccessibilityService") }
        } catch (_: Throwable) {
            false
        }
    }

    private fun requestSafFolder() {
        try {
            safFolderLauncher.launch(null)
        } catch (t: Throwable) {
            Toast.makeText(this, "This phone has no folder picker.", Toast.LENGTH_SHORT).show()
        }
    }

    private fun openAllFilesSettings() {
        try {
            startActivity(
                Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
                    .setData(Uri.parse("package:$packageName"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (_: Throwable) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            } catch (_: Throwable) {
                openAppSettings()
            }
        }
    }

    private fun openAccessibilitySettings() {
        try {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: Throwable) {
            openAppSettings()
        }
    }

    private fun openNotificationSettings() {
        try {
            startActivity(
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (_: Throwable) {
            openAppSettings()
        }
    }

    // ------------------------------------------- m12 wireless debugging / vdisplay

    private fun openDeveloperOptions() {
        try {
            startActivity(
                Intent("com.android.settings.DEVELOPMENT_SETTINGS").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (_: Throwable) {
            try {
                startActivity(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            } catch (t: Throwable) {
                openAppSettings()
            }
        }
    }

    private fun showPairDialog() {
        val portField = OmbM3Components.textField(
            context = this,
            theme = ombTheme,
            label = "Pairing port (blank = auto-discover)",
            keyboardType = InputType.TYPE_CLASS_NUMBER,
            singleLine = true,
            clearable = true,
        )
        val codeField = OmbM3Components.textField(
            context = this,
            theme = ombTheme,
            label = "6-digit pairing code",
            keyboardType = InputType.TYPE_CLASS_NUMBER,
            singleLine = true,
            clearable = true,
        )
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(10), dp(20), 0)
            addView(portField.layout)
            addView(codeField.layout.apply {
                (layoutParams as LinearLayout.LayoutParams).topMargin = dp(10)
            })
        }
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle("Pair Wireless Debugging")
            .setView(box)
            .setPositiveButton("Pair") { _, _ ->
                pairAndConnect(
                    portField.editText.text?.toString()?.trim()?.toIntOrNull() ?: 0,
                    codeField.editText.text?.toString()?.trim().orEmpty(),
                )
            }
            .setNegativeButton("Cancel", null)
            .show()
            .enablePredictiveDismiss()
    }

    private fun pairAndConnect(port: Int, code: String) {
        vdisplayView.text = "Pairing…"
        Thread({
            var message: String
            try {
                val adb = AdbShellManager.get(applicationContext)
                var targetPort = port
                if (targetPort <= 0) {
                    val discovered = adb.discoverPairing(6_000)
                    targetPort = discovered?.second ?: 0
                }
                if (targetPort <= 0) throw IllegalStateException("No pairing service found. Open Developer options > Wireless debugging first.")
                adb.pairWith("127.0.0.1", targetPort, code)
                message = "Paired."
                val connected = try {
                    adb.connectTo(targetPort)
                } catch (t: Throwable) {
                    false
                }
                if (connected) {
                    message += " Connected."
                } else {
                    message += " Reconnect later (Wireless debugging must stay on)."
                }
            } catch (t: Throwable) {
                message = "Pairing failed: ${t.message ?: t.javaClass.simpleName}"
            }
            runOnUiThread {
                vdisplayView.text = message
                refreshVdisplayStatus()
            }
        }, "omb-cc-pair").start()
    }

    private fun refreshVdisplayStatus() {
        Thread({
            val adbState = try {
                AdbShellManager.get(applicationContext).state()
            } catch (t: Throwable) {
                "Unpaired"
            }
            val vdisplay = ShellDisplayClient.readState(applicationContext)
            val text = buildString {
                appendLine("Status        $adbState")
                if (vdisplay != null) {
                    appendLine("Virtual #     ${vdisplay.optInt("displayId", -1)} (${vdisplay.optInt("width", 0)}x${vdisplay.optInt("height", 0)} @${vdisplay.optInt("dpi", 0)}dpi)")
                    appendLine("Daemon        ${try {
                        ShellDisplayClient.status(applicationContext, vdisplay)
                    } catch (t: Throwable) {
                        "ERR ${t.message}"
                    }}")
                } else {
                    append("Virtual #     none (Create Virtual Display to start)")
                }
            }
            runOnUiThread { vdisplayView.text = text }
        }, "omb-cc-vdisplay-status").start()
    }

    private fun vdisplayCreate() {
        vdisplayView.text = "Creating the controlled virtual display…"
        Thread({
            try {
                val state = ShellDisplayClient.create(applicationContext, 720, 1280, 280)
                runOnUiThread {
                    Toast.makeText(this, "Virtual display #${state.optInt("displayId")} created", Toast.LENGTH_SHORT).show()
                    refreshVdisplayStatus()
                }
            } catch (t: Throwable) {
                runOnUiThread {
                    vdisplayView.text = "Create failed: ${t.message ?: t.javaClass.simpleName}"
                }
            }
        }, "omb-cc-vdisplay-create").start()
    }

    private fun watchVirtualScreen() {
        val state = ShellDisplayClient.readState(this)
        if (state == null) {
            Toast.makeText(this, "Create the Virtual Display first", Toast.LENGTH_SHORT).show()
            return
        }
        startActivity(Intent(this, VirtualDisplayViewerActivity::class.java))
    }

    private fun vdisplayClose() {
        Thread({
            ShellDisplayClient.close(applicationContext)
            runOnUiThread { refreshVdisplayStatus() }
        }, "omb-cc-vdisplay-close").start()
    }

    private fun build(): View {
        val scroll = ScrollView(this).apply {
            setBackgroundColor(Color.rgb(20, 20, 20))
            isFillViewport = true
        }
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(28), dp(20), dp(28))
        }
        scroll.addView(column)
        androidx.core.view.ViewCompat.setOnApplyWindowInsetsListener(scroll) { view, insets ->
            val bars = insets.getInsets(
                androidx.core.view.WindowInsetsCompat.Type.systemBars() or androidx.core.view.WindowInsetsCompat.Type.displayCutout(),
            )
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }

        column.addView(title(getString(R.string.control_center_title)))
        column.addView(subtitle(getString(R.string.control_center_subtitle)))

        statusView = card(column)
        statusView.text = "Reading the harness…"

        column.addView(section("Built-in agents"))
        agentsView = card(column)
        agentsView.text = "Checking Codex, OpenCode and DeepSeek…"

        column.addView(section("Workspace"))
        workspaceView = card(column)
        workspaceView.text = "…"
        column.addView(row(
            button("Import files", id_btn_import),
            button("App settings", id_btn_settings),
        ))

        column.addView(section("Logs"))
        column.addView(row(
            smallButton("server.log", id_btn_server_log),
            smallButton("harness.log", id_btn_harness_log),
        ))
        logScroll = ScrollView(this).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(210))
            setBackgroundColor(Color.rgb(24, 24, 26))
        }
        logView = TextView(this).apply {
            setTextColor(Color.rgb(196, 196, 210))
            textSize = 10f
            typeface = android.graphics.Typeface.MONOSPACE
            setPadding(dp(12), dp(10), dp(12), dp(10))
            setTextIsSelectable(true)
        }
        logScroll.addView(logView)
        column.addView(logScroll)

        column.addView(section("Actions"))
        column.addView(row(
            button("Refresh", id_btn_refresh),
            button("Restart harness", id_btn_restart),
        ))
        column.addView(button("Export diagnostics", id_btn_export))

        column.addView(section("Keep the harness alive"))
        column.addView(toggle("Keep screen on", id_sw_keep_awake))
        column.addView(button("Allow background (ignore battery optimizations)", id_btn_battery))

        column.addView(section("Permissions and safety boundaries"))
        safetyView = card(column)
        safetyView.text = "Reading permissions…"
        swSafWrite = toggle("Allow writes outside the workspace (granted scopes)", id_sw_saf_write)
        swSafWrite.setOnCheckedChangeListener { _, checked ->
            val policy = SafetyPolicy.get(this)
            policy.setOutsideMode(if (checked) SafetyPolicy.Mode.ALLOW_AUTHORIZED else SafetyPolicy.Mode.CONFIRM)
            refreshSafety()
        }
        column.addView(swSafWrite)
        btnSaf = button("Grant a folder to the organizer", id_btn_saf)
        btnSaf.setOnClickListener { requestSafFolder() }
        column.addView(btnSaf)
        btnAllFiles = button("All-Files access (system settings)", id_btn_all_files)
        btnAllFiles.setOnClickListener { openAllFilesSettings() }
        column.addView(btnAllFiles)
        btnAccessibility = button("Accessibility Phone Control (system settings)", id_btn_a11y)
        btnAccessibility.setOnClickListener { openAccessibilitySettings() }
        column.addView(btnAccessibility)
        btnNotifications = button("Notifications (system settings)", id_btn_notif)
        btnNotifications.setOnClickListener { openNotificationSettings() }
        column.addView(btnNotifications)
        column.addView(note(
            "The organizer reads and tidies only what you granted: the app's workspace (always), " +
                "folders you grant above, or shared storage after you allow it in the system dialog. " +
                "System folders, other apps' data and credentials are always denied, and deletions go to " +
                "a reversible .trash folder first. Phone control needs the Accessibility switch above; " +
                "it shows a rainbow edge aura and a virtual cursor while the AI operates, and stops instantly " +
                "from the notification.",
        ))

        column.addView(section("Mobile surfaces"))
        column.addView(note("拍照提问 lives in the composer's + menu and in the attachment sheet. This screen opens from the top-right More menu, the ongoing notification and the app shortcut. There is no floating overlay anywhere on the conversation."))

        // Milestone 12 Part 3: peek at the in-app virtual browser.
        column.addView(section("Virtual browser"))
        column.addView(button("Peek at the virtual browser", id_btn_webpeek).apply {
            setOnClickListener { TakeoverWebActivity.peek(this@ControlCenterActivity) }
        })

        // Milestone 12 Part 4: optional Wireless Debugging Virtual Display.
        column.addView(section("Wireless debugging virtual display (optional)"))
        vdisplayView = card(column)
        vdisplayView.text = "Reading wireless debugging state…"
        column.addView(row(
            button("Pair / Connect", id_btn_vdisplay_pair).apply {
                setOnClickListener { showPairDialog() }
            },
            button("Notify me to pair", id_btn_vdisplay_notify).apply {
                setOnClickListener {
                    AdbPairReceiver.postNotification(this@ControlCenterActivity)
                    Toast.makeText(this@ControlCenterActivity, "Reply to the notification with <port>:<code>", Toast.LENGTH_SHORT).show()
                }
            },
        ))
        column.addView(button("Open Developer Options / Wireless Debugging", id_btn_dev).apply {
            setOnClickListener { openDeveloperOptions() }
        })
        column.addView(row(
            button("Create Virtual Display", id_btn_vdisplay_create).apply {
                setOnClickListener { vdisplayCreate() }
            },
            button("Watch Virtual Screen", id_btn_vdisplay_watch).apply {
                setOnClickListener { watchVirtualScreen() }
            },
        ))
        column.addView(button("Close Virtual Screen", id_btn_vdisplay_close).apply {
            setOnClickListener { vdisplayClose() }
        })
        autoReconnectSwitch = toggle("Auto-reconnect", id_sw_auto_reconnect)
        autoReconnectSwitch.isChecked = getSharedPreferences(UI_PREFS, MODE_PRIVATE).getBoolean(PREF_AUTO_RECONNECT, true)
        autoReconnectSwitch.setOnCheckedChangeListener { _, checked ->
            getSharedPreferences(UI_PREFS, MODE_PRIVATE).edit().putBoolean(PREF_AUTO_RECONNECT, checked).apply()
        }
        column.addView(autoReconnectSwitch)

        column.addView(note("The harness runs as a foreground service on 127.0.0.1:${BackendClient.PORT}. Some phone makers freeze background work unless this app is exempt."))
        return scroll
    }

    private fun refreshAll() {
        if (refreshing) return
        refreshing = true
        refreshLog()
        Thread({
            val status = HarnessStatusStore.read(this) ?: HarnessStatus()
            val health = BackendClient.health(BackendClient.storedToken(this))
            val instances = try {
                val response = BackendClient.authorized(this, "GET", "/api/instances", timeoutMs = 8_000)
                if (response.code in 200..299) JSONObject(response.body) else null
            } catch (_: Throwable) {
                null
            }
            runOnUiThread {
                renderStatus(status, health)
                renderAgents(instances)
                renderWorkspace()
                refreshing = false
            }
        }, "omb-control").start()
    }

    private fun renderStatus(status: HarnessStatus, health: JSONObject?) {
        val env = AppEnv(this)
        val uptime = if (status.phase == HarnessPhase.READY) {
            val seconds = ((System.currentTimeMillis() - status.updatedAt) / 1000).coerceAtLeast(0)
            "${seconds / 60}m ${seconds % 60}s"
        } else {
            "—"
        }
        val updating = health?.optString("version").orEmpty()
        statusView.text = buildString {
            appendLine("Phase      ${status.phase.wire} · ${status.message.ifBlank { "—" }}")
            appendLine("Server     ${if (health != null) "healthy" else "no answer"} · 127.0.0.1:${BackendClient.PORT}")
            appendLine("PID        ${status.pid}   uptime $uptime")
            appendLine("App        ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE}) · ${android.os.Build.MODEL}")
            appendLine("Harness    ${updating.ifBlank { HealthVersion(health) }}")
            append("Storage    ${env.filesDir.absolutePath}")
        }
    }

    private fun HealthVersion(health: JSONObject?): String =
        health?.optString("version")?.takeIf { it.isNotBlank() } ?: "—"

    private fun renderAgents(instances: JSONObject?) {
        val array = instances?.optJSONArray("instances")
        if (array == null) {
            agentsView.text = "Unavailable: the server did not answer /api/instances."
            return
        }
        val wanted = listOf("codex" to "Codex", "opencodeGo" to "OpenCode", "deepseek" to "DeepSeek dsh")
        agentsView.text = buildString {
            for ((id, label) in wanted) {
                var line = "$label: not reported"
                for (index in 0 until array.length()) {
                    val entry = array.optJSONObject(index) ?: continue
                    if (entry.optString("instanceId") != id) continue
                    val snapshot = entry.optJSONObject("snapshot") ?: JSONObject()
                    val state = snapshot.optString("state").ifBlank { "unknown" }
                    val version = snapshot.optString("version")
                    line = if (state == "available") {
                        "$label: available${if (version.isNotBlank()) " · $version" else ""}"
                    } else {
                        "$label: $state${snapshot.optString("reason").takeIf { it.isNotBlank() }?.let { " · $it" } ?: ""}"
                    }
                }
                appendLine(line)
            }
            append("Android device tools: ${if (AppEnv(this@ControlCenterActivity).androidMcpServer.isFile) "registered" else "missing"}")
        }
    }

    private fun renderWorkspace() {
        val workspace = WorkspaceStore(this).active()
        workspaceView.text = buildString {
            appendLine(workspace.name)
            appendLine(workspace.dir.absolutePath)
            val files = workspace.dir.listFiles()?.size ?: 0
            append("$files entries · tap Import files to copy documents into imports/")
        }
    }

    private fun refreshLog() {
        val env = AppEnv(this)
        val file = if (showingServerLog) env.serverLog else env.harnessLog
        val lines = env.tail(file, 400).joinToString("\n")
        logView.text = lines.ifBlank { "(no entries yet)" }
        logScroll.post { logScroll.fullScroll(View.FOCUS_DOWN) }
    }

    private fun importFiles() {
        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }, REQUEST_IMPORT)
    }

    @Deprecated("startActivityForResult keeps this screen independent of the main activity's WebView launchers")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_IMPORT || resultCode != RESULT_OK || data == null) return
        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip -> for (index in 0 until clip.itemCount) clip.getItemAt(index)?.uri?.let(uris::add) }
        data.data?.let(uris::add)
        if (uris.isEmpty()) return
        Toast.makeText(this, "Importing ${uris.size} file(s)…", Toast.LENGTH_SHORT).show()
        Thread({
            val result = WorkspaceStore(this).importUris(uris)
            runOnUiThread {
                Toast.makeText(this, "Imported ${result.optInt("count")} file(s)", Toast.LENGTH_SHORT).show()
                renderWorkspace()
            }
        }, "omb-control-import").start()
    }

    private fun exportDiagnostics() {
        Toast.makeText(this, "Building diagnostics…", Toast.LENGTH_SHORT).show()
        Thread({
            val path = DiagnosticsExporter.exportAndShare(this)
            runOnUiThread {
                Toast.makeText(
                    this,
                    if (path != null) "Diagnostics ready — choose where to send them" else "Could not build diagnostics",
                    Toast.LENGTH_SHORT,
                ).show()
            }
        }, "omb-control-export").start()
    }

    private fun openAppSettings() {
        try {
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).setData(Uri.parse("package:$packageName")))
        } catch (_: Throwable) {
            openAppSettingsFallback()
        }
    }

    private fun openAppSettingsFallback() {
        try {
            startActivity(Intent(Settings.ACTION_SETTINGS))
        } catch (_: Throwable) {
        }
    }

    private fun requestIgnoreBatteryOptimizations() {
        val power = getSystemService(POWER_SERVICE) as? PowerManager
        if (power?.isIgnoringBatteryOptimizations(packageName) == true) {
            Toast.makeText(this, "Already exempt from battery optimizations", Toast.LENGTH_SHORT).show()
            return
        }
        try {
            startActivity(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                    .setData(Uri.parse("package:$packageName")),
            )
        } catch (_: Throwable) {
            try {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            } catch (_: Throwable) {
                Toast.makeText(this, "This phone has no battery optimization screen.", Toast.LENGTH_SHORT).show()
            }
        }
    }

    // ------------------------------------------------------------- widgets

    private fun title(text: String) = TextView(this).apply {
        this.text = text
        setTextColor(Color.rgb(244, 244, 246))
        textSize = 22f
        setTypeface(typeface, android.graphics.Typeface.BOLD)
    }

    private fun subtitle(text: String) = TextView(this).apply {
        this.text = text
        setTextColor(Color.rgb(154, 154, 165))
        textSize = 12f
        setPadding(0, dp(2), 0, dp(10))
    }

    private fun section(text: String) = TextView(this).apply {
        this.text = text.uppercase(Locale.US)
        setTextColor(Color.rgb(139, 124, 255))
        textSize = 11f
        letterSpacing = 0.08f
        setPadding(0, dp(20), 0, dp(8))
    }

    private fun card(parent: LinearLayout): TextView {
        val view = TextView(this).apply {
            setTextColor(Color.rgb(226, 226, 234))
            textSize = 12f
            setLineSpacing(dp(2).toFloat(), 1f)
            setPadding(dp(14), dp(12), dp(14), dp(12))
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(Color.rgb(23, 23, 27))
                setStroke(dp(1), Color.rgb(42, 42, 49))
            }
        }
        parent.addView(view, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        return view
    }

    private fun note(text: String) = TextView(this).apply {
        this.text = text
        setTextColor(Color.rgb(154, 154, 165))
        textSize = 11f
        setPadding(0, dp(10), 0, 0)
    }

    private fun row(vararg children: View): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        setPadding(0, dp(4), 0, dp(4))
        for (child in children) {
            addView(child, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginEnd = dp(6)
            })
        }
    }

    private fun button(text: String, id: Int): Button = Button(this).apply {
        this.id = id
        this.text = text
        textSize = 12f
        isAllCaps = false
        setTextColor(Color.rgb(244, 244, 246))
        background = GradientDrawable().apply {
            cornerRadius = dp(12).toFloat()
            setColor(Color.rgb(35, 35, 43))
            setStroke(dp(1), Color.rgb(56, 56, 68))
        }
        setPadding(dp(10), dp(8), dp(10), dp(8))
    }

    private fun smallButton(text: String, id: Int): Button = button(text, id).apply {
        textSize = 10f
    }

    private fun toggle(text: String, id: Int): Switch = Switch(this).apply {
        this.id = id
        this.text = text
        setTextColor(Color.rgb(226, 226, 234))
        textSize = 13f
        setPadding(0, dp(6), 0, dp(6))
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    private companion object {
        const val REQUEST_IMPORT = 7101
        const val UI_PREFS = "omb_ui"
        const val PREF_KEEP_AWAKE = "keep_awake"
        const val PREF_AUTO_RECONNECT = "adb_auto_reconnect"

        // Stable ids for findViewById without an XML layout.
        const val id_btn_server_log = 0x0A000001
        const val id_btn_harness_log = 0x0A000002
        const val id_btn_refresh = 0x0A000003
        const val id_btn_import = 0x0A000004
        const val id_btn_export = 0x0A000005
        const val id_btn_restart = 0x0A000006
        const val id_btn_settings = 0x0A000007
        const val id_btn_battery = 0x0A000008
        const val id_sw_keep_awake = 0x0A000009
        const val id_btn_saf = 0x0A00000A
        const val id_btn_all_files = 0x0A00000B
        const val id_btn_a11y = 0x0A00000C
        const val id_btn_notif = 0x0A00000D
        const val id_sw_saf_write = 0x0A00000E
        const val id_btn_webpeek = 0x0A00000F
        const val id_btn_vdisplay_pair = 0x0A000010
        const val id_btn_vdisplay_notify = 0x0A000011
        const val id_btn_dev = 0x0A000012
        const val id_btn_vdisplay_create = 0x0A000013
        const val id_btn_vdisplay_watch = 0x0A000014
        const val id_btn_vdisplay_close = 0x0A000015
        const val id_sw_auto_reconnect = 0x0A000016
    }
}
