package com.openmausbot.android

import android.content.Context
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket

/**
 * Milestone 12 Part 4: the shell-hosted controlled VirtualDisplay daemon.
 *
 * `:app` runs unprivileged (untrusted_app) and cannot create real virtual
 * displays, but `com.android.shell` (UID 2000) holds CREATE_VIRTUAL_DEVICE,
 * MANAGE_DISPLAYS, ADD_TRUSTED_DISPLAY, ACCESS_SURFACE_FLINGER,
 * CAPTURE_VIDEO_OUTPUT and INJECT_EVENTS on Android 15-17 (verified on both
 * the emulator and the OPPO Find X8 Pro). So the paired ADB shell launches
 * THIS class inside our own APK:
 *
 *   CLASSPATH=<apkPath> app_process / com.openmausbot.android.ShellDisplayDaemon \
 *     --port=<p> --token=<t> --w=720 --h=1280 --dpi=280
 *
 * It runs as shell, creates one [VirtualDisplay] backed by an [ImageReader]
 * surface, and serves a tiny newline command protocol on 127.0.0.1:<port>
 * (token-authenticated): status / screenshot / launch / tap / swipe / key /
 * text / bring / close. Everything cleans up on `close` or process exit.
 */
class ShellDisplayDaemon {

    private var width = 720
    private var height = 1280
    private var dpi = 280
    private var token = ""
    private var port = 0

    private var virtualDisplay: VirtualDisplay? = null
    private var imageReader: ImageReader? = null
    private var displayId = -1

    private lateinit var handlerThread: HandlerThread
    private lateinit var handler: Handler
    private var server: ServerSocket? = null

    private fun run(args: Array<String>) {
        for (arg in args) {
            when {
                arg.startsWith("--port=") -> port = arg.substringAfter('=').toIntOrNull() ?: 0
                arg.startsWith("--token=") -> token = arg.substringAfter('=')
                arg.startsWith("--w=") -> width = arg.substringAfter('=').toIntOrNull() ?: 720
                arg.startsWith("--h=") -> height = arg.substringAfter('=').toIntOrNull() ?: 1280
                arg.startsWith("--dpi=") -> dpi = arg.substringAfter('=').toIntOrNull() ?: 280
            }
        }
        if (port <= 0 || token.isBlank()) {
            System.err.println("ShellDisplayDaemon requires --port and --token")
            Runtime.getRuntime().exit(2)
        }

        handlerThread = HandlerThread("ShellDisplayDaemon").apply { start() }
        handler = Handler(handlerThread.looper)

        // A usable Context as shell: ActivityThread.systemMain().getSystemContext()
        // (the same trick system `cmd`/`svc` tools use under app_process).
        // ActivityThread is hidden from the SDK, so both hops go through
        // reflection.
        val context: Context = try {
            // systemMain() constructs ActivityThread on this thread and reads
            // the main Looper: prepare it first (the classic app_process
            // recipe) or the runtime throws "Can't create handler inside
            // thread that has not called Looper.prepare()".
            if (Looper.getMainLooper() == null) Looper.prepareMainLooper()
            val threadClass = Class.forName("android.app.ActivityThread")
            val thread = threadClass.getMethod("systemMain").invoke(null)
            val method = thread.javaClass.getMethod("getSystemContext")
            method.invoke(thread) as Context
        } catch (t: Throwable) {
            // InvocationTargetException hides the real failure; unwrap the
            // full cause chain so shell users see the actual error.
            var cause: Throwable? = t
            while (cause != null) {
                System.err.println("ShellDisplayDaemon: cannot obtain system context: ${cause.javaClass.name}: ${cause.message}")
                cause = cause.cause
            }
            throw IllegalStateException("ShellDisplayDaemon: cannot obtain system context", t)
        }

        createVirtualDisplay(context)

        server = ServerSocket(port, 4, InetAddress.getByName("127.0.0.1"))
        while (!server!!.isClosed) {
            val client = try {
                server!!.accept()
            } catch (t: Throwable) {
                break
            }
            serve(client)
        }
        cleanup()
        handlerThread.quitSafely()
    }

    /** Flags are tried in order: trusted own-display first, then fallbacks. */
    private fun createVirtualDisplay(context: Context) {
        val manager = try {
            // DisplayManager stamps every createVirtualDisplay call with the
            // CONTEXT's packageName; the system context says "android", which
            // does not match the shell uid and throws SecurityException
            // ("packageName must match the calling uid"). The shell uid owns
            // com.android.shell, so ask through that package's context.
            context.createPackageContext("com.android.shell", 0)
        } catch (t: Throwable) {
            System.err.println("ShellDisplayDaemon: com.android.shell package context unavailable: $t; falling back to system context")
            context
        }.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
        imageReader = reader
        val name = "OpenMausBotControlled"
        val flagSets = listOf(
            // PUBLIC | OWN_CONTENT_ONLY | OWN_DISPLAY | TRUSTED | CAN_SHOW_WITH_INSECURE_KEYGUARD
            FLAG_PUBLIC or FLAG_OWN_CONTENT_ONLY or FLAG_OWN_DISPLAY or FLAG_TRUSTED or FLAG_CAN_SHOW_WITH_INSECURE_KEYGUARD,
            // PUBLIC | OWN_CONTENT_ONLY | TRUSTED
            FLAG_PUBLIC or FLAG_OWN_CONTENT_ONLY or FLAG_TRUSTED,
            // PUBLIC | OWN_CONTENT_ONLY
            FLAG_PUBLIC or FLAG_OWN_CONTENT_ONLY,
            // PRESENTATION | OWN_CONTENT_ONLY
            FLAG_PRESENTATION or FLAG_OWN_CONTENT_ONLY,
        )
        var lastError: Throwable? = null
        for (flags in flagSets) {
            try {
                val display = manager.createVirtualDisplay(
                    name, width, height, dpi, reader.surface, flags,
                )
                if (display != null && display.display.displayId > 0) {
                    virtualDisplay = display
                    displayId = display.display.displayId
                    return
                }
                display?.release()
            } catch (t: Throwable) {
                lastError = t
            }
        }
        System.err.println("ShellDisplayDaemon: could not create the virtual display: $lastError")
        Runtime.getRuntime().exit(4)
    }

    private fun serve(client: Socket) {
        client.use { socket ->
            socket.soTimeout = 20_000
            try {
                val input = socket.getInputStream()
                val output = socket.getOutputStream()
                var line = readLine(input) ?: return@use
                line = line.trim()
                if (line.isEmpty()) return@use
                val authed = line.startsWith("auth ")
                if (!authed || line.substringAfter("auth ").trim() != token) {
                    writeLine(output, "ERR bad token")
                    return@use
                }
                val command = readLine(input)?.trim() ?: return@use
                handle(command, output)
            } catch (t: Throwable) {
                try {
                    writeLine(socket.getOutputStream(), "ERR ${t.message ?: t.javaClass.simpleName}")
                } catch (_: Throwable) {
                }
            }
        }
    }

    private fun handle(command: String, output: OutputStream) {
        val parts = command.split(" ")
        when (parts.firstOrNull() ?: "") {
            "status" -> writeLine(output, "OK displayId=$displayId w=$width h=$height dpi=$dpi")
            "screenshot" -> {
                val png = screenshotPng()
                if (png == null) {
                    writeLine(output, "ERR no frame available")
                } else {
                    writeLine(output, "PNG ${png.size}")
                    output.write(png)
                    output.flush()
                }
            }
            "launch" -> {
                val target = parts.getOrNull(1)?.trim() ?: ""
                if (target.isEmpty()) {
                    writeLine(output, "ERR package required")
                } else if (!AutomationPolicy.validPackageName(target)) {
                    writeLine(output, "ERR invalid package name")
                } else {
                    val component = resolveLauncherComponent(target)
                    if (component == null) {
                        writeLine(output, "ERR no launchable activity for $target")
                    } else {
                        val result = exec(
                            "/system/bin/am", "start", "--display", displayId.toString(), component,
                        )
                        writeLine(output, if (result.contains("Error") || result.isBlank()) "ERR ${result.trim()}" else "OK launched")
                    }
                }
            }
            "tap" -> {
                val x = parts.getOrNull(1)?.toFloatOrNull()
                val y = parts.getOrNull(2)?.toFloatOrNull()
                if (x == null || y == null) writeLine(output, "ERR x y required")
                else {
                    exec("/system/bin/input", "-d", displayId.toString(), "tap", x.toInt().toString(), y.toInt().toString())
                    writeLine(output, "OK tapped")
                }
            }
            "swipe" -> {
                val x1 = parts.getOrNull(1)?.toIntOrNull()
                val y1 = parts.getOrNull(2)?.toIntOrNull()
                val x2 = parts.getOrNull(3)?.toIntOrNull()
                val y2 = parts.getOrNull(4)?.toIntOrNull()
                val duration = (parts.getOrNull(5)?.toIntOrNull() ?: 300).coerceIn(1, 60_000)
                if (x1 == null || y1 == null || x2 == null || y2 == null) {
                    writeLine(output, "ERR x1 y1 x2 y2 required")
                } else {
                    exec(
                        "/system/bin/input", "-d", displayId.toString(), "swipe",
                        x1.toString(), y1.toString(), x2.toString(), y2.toString(), duration.toString(),
                    )
                    writeLine(output, "OK swiped")
                }
            }
            "key" -> {
                val code = parts.getOrNull(1)?.toIntOrNull() ?: -1
                if (code <= 0) writeLine(output, "ERR keycode required")
                else {
                    exec("/system/bin/input", "-d", displayId.toString(), "keyevent", code.toString())
                    writeLine(output, "OK keyed")
                }
            }
            "text" -> {
                val text = parts.drop(1).joinToString(" ")
                if (text.isBlank()) writeLine(output, "ERR text required")
                else {
                    // Array argument, never a shell: text is passed verbatim as one argv entry.
                    exec("/system/bin/input", "-d", displayId.toString(), "text", text)
                    writeLine(output, "OK typed")
                }
            }
            "bring" -> {
                // Bring the current top app of the virtual display onto the
                // main screen (display 0) without closing anything.
                val top = topPackage()
                if (top.isBlank()) {
                    writeLine(output, "ERR no app on the virtual display")
                } else if (!AutomationPolicy.validPackageName(top)) {
                    writeLine(output, "ERR invalid top package")
                } else {
                    val component = resolveLauncherComponent(top)
                    if (component == null) {
                        writeLine(output, "ERR no launchable activity for $top")
                    } else {
                        exec("/system/bin/am", "start", "--display", "0", component)
                        writeLine(output, "OK brought $top")
                    }
                }
            }
            "close" -> {
                writeLine(output, "OK closing")
                // The server thread keeps serving; teardown happens after the
                // socket loop notices the close request.
                closeRequested = true
                Thread {
                    try {
                        Thread.sleep(150)
                    } catch (_: InterruptedException) {
                    }
                    try {
                        server?.close()
                    } catch (_: Throwable) {
                    }
                }.start()
            }
            else -> writeLine(output, "ERR unknown command")
        }
    }

    @Volatile private var closeRequested = false

    /** Renders the newest ImageReader frame into PNG bytes. */
    private fun screenshotPng(): ByteArray? {
        val reader = imageReader ?: return null
        val image = try {
            reader.acquireLatestImage()
        } catch (t: Throwable) {
            null
        } ?: return null
        try {
            val plane = image.planes[0]
            val rowStride = plane.rowStride
            val pixelStride = plane.pixelStride
            val bitmap = android.graphics.Bitmap.createBitmap(width, height, android.graphics.Bitmap.Config.ARGB_8888)
            val buffer = plane.buffer
            buffer.rewind()
            if (rowStride == width * pixelStride) {
                bitmap.copyPixelsFromBuffer(buffer)
            } else {
                // Padded rows: copy row by row into a tightly packed buffer.
                val packed = java.nio.ByteBuffer.allocate(width * height * pixelStride)
                for (row in 0 until height) {
                    buffer.position(row * rowStride)
                    buffer.limit(row * rowStride + width * pixelStride)
                    packed.put(buffer.slice())
                }
                packed.rewind()
                bitmap.copyPixelsFromBuffer(packed)
            }
            val out = ByteArrayOutputStream()
            bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 90, out)
            bitmap.recycle()
            return out.toByteArray()
        } finally {
            image.close()
        }
    }

    /** Resolves a strict package name to its launcher component without a shell. */
    private fun resolveLauncherComponent(pkg: String): String? {
        if (!AutomationPolicy.validPackageName(pkg)) return null
        val result = exec(
            "/system/bin/cmd", "package", "resolve-activity", "--brief",
            "-c", "android.intent.category.LAUNCHER", pkg,
        )
        val component = result.lineSequence()
            .map { it.trim() }
            .lastOrNull { it.isNotBlank() && !it.startsWith("No activity") && it.contains("/") }
            ?: return null
        return component.takeIf { Regex("^[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+$").matches(it) }
    }

    /** Best-effort foreground package of the virtual display. */
    private fun topPackage(): String {
        return try {
            val result = exec("/system/bin/dumpsys", "activity", "activities", "--display", displayId.toString())
            val preferred = result.lineSequence().firstOrNull { it.contains("topResumedActivity") }
                ?: result.lineSequence().firstOrNull { it.contains("mResumedActivity") }
                ?: result.lineSequence().firstOrNull { it.contains("ResumedActivity") }
                ?: return ""
            Regex("([a-zA-Z0-9_.]+)/").find(preferred)?.groupValues?.get(1)?.takeIf(AutomationPolicy::validPackageName) ?: ""
        } catch (t: Throwable) {
            ""
        }
    }

    /** Runs a system tool directly with argv (no shell interpretation). */
    private fun exec(vararg argv: String): String = try {
        val process = ProcessBuilder(*argv)
            .redirectErrorStream(true)
            .start()
        val out = process.inputStream.readBytes().toString(Charsets.UTF_8)
        if (!process.waitFor(15, java.util.concurrent.TimeUnit.SECONDS)) {
            process.destroyForcibly()
            ""
        } else {
            out
        }
    } catch (t: Throwable) {
        ""
    }

    private fun cleanup() {
        try {
            virtualDisplay?.release()
        } catch (_: Throwable) {
        }
        try {
            imageReader?.close()
        } catch (_: Throwable) {
        }
        virtualDisplay = null
        imageReader = null
    }

    private fun readLine(input: InputStream): String? {
        val buffer = StringBuilder()
        while (buffer.length < 8 * 1024) {
            val value = input.read()
            if (value < 0) return if (buffer.isEmpty()) null else buffer.toString()
            if (value == '\n'.code) return buffer.toString()
            buffer.append(value.toChar())
        }
        return buffer.toString()
    }

    private fun writeLine(output: OutputStream, line: String) {
        output.write("$line\n".toByteArray(Charsets.UTF_8))
        output.flush()
    }

    companion object {
        // DisplayManager virtual-display flag values (AOSP):
        const val FLAG_PUBLIC = 1 shl 0
        const val FLAG_PRESENTATION = 1 shl 1
        const val FLAG_OWN_CONTENT_ONLY = 1 shl 3
        const val FLAG_CAN_SHOW_WITH_INSECURE_KEYGUARD = 1 shl 5
        const val FLAG_OWN_DISPLAY = 1 shl 7 // hidden: gives a real secondary displayId
        const val FLAG_TRUSTED = 1 shl 10 // hidden ADD_TRUSTED_DISPLAY-gated

        @JvmStatic
        fun main(args: Array<String>) {
            ShellDisplayDaemon().run(args)
        }
    }
}
