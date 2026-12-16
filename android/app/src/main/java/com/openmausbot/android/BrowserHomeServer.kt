package com.openmausbot.android

import android.util.Log
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The virtual browser's start page, served by the app itself.
 *
 * A fixed, in-memory HTML page on a loopback-only ephemeral port. No file
 * system, no app state and no credentials are reachable from it: it exists so
 * a new browser has a real local page ("new tab") and so the browser can be
 * smoke-tested offline. The socket closes when the browser window does.
 */
object BrowserHomeServer {

    private const val TAG = "OMB-BrowserHome"

    private val starting = AtomicBoolean(false)
    private val started = AtomicBoolean(false)

    @Volatile private var socket: ServerSocket? = null

    @Volatile private var port = 0

    fun ensureStarted() {
        val live = socket
        if (live != null && !live.isClosed) return
        if (!starting.compareAndSet(false, true)) return
        Thread({
            try {
                val server = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
                server.soTimeout = 4_000
                socket = server
                port = server.localPort
                started.set(true)
                starting.set(false)
                Log.i(TAG, "start page on http://127.0.0.1:$port/")
                while (!server.isClosed) {
                    val client = try {
                        server.accept()
                    } catch (_: Throwable) {
                        if (server.isClosed) break else continue
                    }
                    try {
                        serve(client)
                    } catch (_: Throwable) {
                    } finally {
                        try {
                            client.close()
                        } catch (_: Throwable) {
                        }
                    }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "start page server failed", t)
            } finally {
                port = 0
                socket = null
                started.set(false)
                starting.set(false)
            }
        }, "omb-browser-home").apply { isDaemon = true }.start()
    }

    fun homeUrl(): String? = if (started.get() && port > 0) "http://127.0.0.1:$port/" else null

    fun stop() {
        try {
            socket?.close()
        } catch (_: Throwable) {
        }
        socket = null
        port = 0
        started.set(false)
    }

    private fun serve(client: Socket) {
        client.soTimeout = 4_000
        val reader = BufferedReader(InputStreamReader(client.getInputStream(), Charsets.US_ASCII))
        val requestLine = reader.readLine() ?: return
        val parts = requestLine.split(' ')
        val path = if (parts.size >= 2) parts[1].substringBefore('?') else "/"
        while (true) {
            val line = reader.readLine() ?: break
            if (line.isEmpty()) break
        }
        var extraHeader = ""
        val (status, contentType, body) = when (path) {
            "/", "/index.html", "/home" -> Triple("200 OK", "text/html; charset=utf-8", HOME_PAGE)
            "/second" -> Triple("200 OK", "text/html; charset=utf-8", SECOND_PAGE)
            // Browser-v2 test routes: a page long enough to find in, a form with
            // a file input, a download link and a page that needs a desktop UA.
            "/find" -> Triple("200 OK", "text/html; charset=utf-8", FIND_PAGE)
            "/form" -> Triple("200 OK", "text/html; charset=utf-8", FORM_PAGE)
            "/desktop" -> Triple("200 OK", "text/html; charset=utf-8", desktopPage())
            "/download" -> {
                extraHeader = "Content-Disposition: attachment; filename=\"omb-browser-test.txt\"\r\n"
                Triple("200 OK", "text/plain; charset=utf-8", DOWNLOAD_BODY)
            }
            // Smoke-test route: a first-party cookie the browser profile may keep,
            // which never reaches the app's own cookie jar.
            "/set-cookie" -> {
                extraHeader = "Set-Cookie: omb_browser_test=1; Path=/; SameSite=Lax\r\n"
                Triple("200 OK", "text/html; charset=utf-8", COOKIE_PAGE)
            }
            "/health" -> Triple("200 OK", "application/json; charset=utf-8", "{\"ok\":true}")
            "/favicon.ico" -> Triple("204 No Content", "text/plain; charset=utf-8", "")
            else -> Triple("404 Not Found", "text/html; charset=utf-8", NOT_FOUND_PAGE)
        }
        val bytes = body.toByteArray(Charsets.UTF_8)
        val head = "HTTP/1.1 $status\r\n" +
            "Content-Type: $contentType\r\n" +
            "Content-Length: ${bytes.size}\r\n" +
            "Cache-Control: no-store\r\n" +
            "Referrer-Policy: no-referrer\r\n" +
            extraHeader +
            "Connection: close\r\n\r\n"
        val out = client.getOutputStream()
        out.write(head.toByteArray(Charsets.US_ASCII))
        if (bytes.isNotEmpty()) out.write(bytes)
        out.flush()
    }

    private const val STYLE = """
    :root { color-scheme: dark; }
    * { box-sizing: border-box; }
    body { margin: 0; background: #141414; color: #f4f4f6;
           font: 15px/1.5 -apple-system, "Segoe UI", Roboto, sans-serif; }
    .wrap { max-width: 560px; margin: 0 auto; padding: 44px 22px 32px; }
    .badge { display: inline-block; font-size: 11px; letter-spacing: .08em;
             text-transform: uppercase; color: #8b7cff; border: 1px solid #3a3550;
             border-radius: 999px; padding: 3px 10px; }
    h1 { font-size: 24px; margin: 16px 0 8px; }
    p { color: #9a9aa5; margin: 0 0 14px; }
    .card { background: #1b1b20; border: 1px solid #2a2a31; border-radius: 14px;
            padding: 16px 18px; margin: 16px 0; }
    .card h2 { font-size: 13px; margin: 0 0 8px; color: #f4f4f6; }
    ul { margin: 0; padding-left: 18px; color: #9a9aa5; }
    li { margin: 5px 0; }
    a { color: #a99dff; text-decoration: none; }
    a:hover { text-decoration: underline; }
    .links { display: flex; flex-wrap: wrap; gap: 10px; margin-top: 18px; }
    .links a { border: 1px solid #33333c; border-radius: 10px; padding: 9px 13px;
               background: #1b1b20; }
    .foot { margin-top: 26px; font-size: 12px; color: #6f6f7a; }
    """

    private const val HOME_PAGE = "<!doctype html><html><head><meta charset=\"utf-8\">" +
        "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" +
        "<title>Virtual Browser</title><style>$STYLE</style></head><body><div class=\"wrap\">" +
        "<span class=\"badge\">OpenMausBot</span>" +
        "<h1>Virtual Browser</h1>" +
        "<p>A real browser window on this phone. Pages open outside the app's own session, " +
        "so no app cookie or sign-in is shared with them.</p>" +
        "<div class=\"card\"><h2>What works here</h2><ul>" +
        "<li>http and https pages, tabs, find in page, share, desktop/mobile UA and zoom</li>" +
        "<li>Downloads and uploads, with the same safe pickers the app uses</li>" +
        "<li>Agent control through window.ogb.browser and the android_browser_* tools</li>" +
        "<li>Separate cookie jar and storage, no file or javascript: URLs</li>" +
        "</ul></div>" +
        "<div class=\"links\">" +
        "<a href=\"/second\" id=\"second-link\">Open the second page</a>" +
        "<a href=\"/find\" id=\"find-link\">Find-in-page test page</a>" +
        "<a href=\"/form\" id=\"form-link\">Upload and download test page</a>" +
        "<a href=\"/desktop\" id=\"desktop-link\">Desktop or mobile test page</a>" +
        "<a href=\"https://example.com/\" rel=\"noopener\">Open example.com</a>" +
        "</div>" +
        "<p class=\"foot\">This page is served by the app on 127.0.0.1 only.</p>" +
        "</div></body></html>"

    private const val SECOND_PAGE = "<!doctype html><html><head><meta charset=\"utf-8\">" +
        "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" +
        "<title>Second page</title><style>$STYLE</style></head><body><div class=\"wrap\">" +
        "<span class=\"badge\">Test page</span>" +
        "<h1>Second page</h1>" +
        "<p>The browser navigated to another page, so Back returns to the start page " +
        "and Forward brings this one back.</p>" +
        "<div class=\"links\"><a href=\"/\">Back to the start page</a></div>" +
        "</div></body></html>"

    private const val COOKIE_PAGE = "<!doctype html><html><head><meta charset=\"utf-8\">" +
        "<title>Cookie set</title><style>$STYLE</style></head><body><div class=\"wrap\">" +
        "<span class=\"badge\">Test page</span>" +
        "<h1>Cookie set</h1>" +
        "<p>This first-party cookie lives only in the virtual browser profile. " +
        "browser.sites lists it; browser.signOut clears it.</p>" +
        "<div class=\"links\"><a href=\"/\">Back to the start page</a></div>" +
        "</div></body></html>"

    private val FIND_PAGE = "<!doctype html><html><head><meta charset=\"utf-8\">" +
        "<title>Find in page</title><style>$STYLE</style></head><body><div class=\"wrap\">" +
        "<span class=\"badge\">Test page</span><h1>Find in page</h1>" +
        "<p>This page repeats one word so find-in-page has something to match: " +
        "browser. browser. browser. browser. browser. browser.</p>" +
        "<p>Scroll a little: " + "filler text for a longer page. ".repeat(20) + "</p>" +
        "<div class=\"links\"><a href=\"/\">Back to the start page</a></div>" +
        "</div></body></html>"

    private const val FORM_PAGE = "<!doctype html><html><head><meta charset=\"utf-8\">" +
        "<title>Upload and download</title><style>$STYLE</style></head><body><div class=\"wrap\">" +
        "<span class=\"badge\">Test page</span><h1>Upload and download</h1>" +
        "<p>A real file input: choosing a file must open the app's own picker sheet.</p>" +
        "<input id=\"file\" type=\"file\" />" +
        "<p id=\"picked\">No file chosen yet.</p>" +
        "<script>document.getElementById('file').addEventListener('change',function(){" +
        "var f=this.files&&this.files[0];document.getElementById('picked').textContent=" +
        "f?('Chosen: '+f.name):'No file chosen yet.';});</script>" +
        "<div class=\"links\"><a id=\"download-link\" href=\"/download\" download>Download a test file</a>" +
        "<a href=\"/\">Back to the start page</a></div>" +
        "</div></body></html>"

    private const val DOWNLOAD_BODY = "OpenMausBot virtual browser download test.\n"

    private fun desktopPage(): String = "<!doctype html><html><head><meta charset=\"utf-8\">" +
        "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" +
        "<title>Desktop or mobile</title><style>$STYLE</style></head><body><div class=\"wrap\">" +
        "<span class=\"badge\">Test page</span><h1>Desktop or mobile</h1>" +
        "<p id=\"ua\"></p><p id=\"viewport\"></p>" +
        "<script>document.getElementById('ua').textContent='User agent: '+navigator.userAgent;" +
        "document.getElementById('viewport').textContent='Viewport: '+window.innerWidth+'x'+window.innerHeight;" +
        "</script><div class=\"links\"><a href=\"/\">Back to the start page</a></div>" +
        "</div></body></html>"

    private const val NOT_FOUND_PAGE = "<!doctype html><html><head><meta charset=\"utf-8\">" +
        "<title>Not found</title><style>$STYLE</style></head><body><div class=\"wrap\">" +
        "<h1>Not found</h1><p>This start page has no such route.</p>" +
        "<div class=\"links\"><a href=\"/\">Back to the start page</a></div>" +
        "</div></body></html>"
}
