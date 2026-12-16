package com.openmausbot.android.feature.flutter

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.os.ParcelFileDescriptor
import android.os.PersistableBundle
import android.system.Os
import android.system.OsConstants
import com.openmausbot.android.RemoteComputerLink
import com.openmausbot.android.feature.surfaces.SurfacesState
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.BasicFileAttributes
import org.json.JSONObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Local phone only. The caller has consumed a native one-shot consent lease;
 * [approved] rechecks its peer, expiry and currently selected workspace.
 * A pause creates a new capability table, including for in-flight listings. */
internal class PhoneRelayFiles(
    private val epoch: () -> Long,
    private val approved: (String, String, String, Map<*, *>) -> Boolean,
) {
    @Volatile private var grants = table()

    fun close() { grants = table() }

    fun label(id: String, kind: String, body: Map<*, *>): String? =
        grants.label(id, epoch(), kind, body)

    suspend fun execute(
        activity: android.content.Context, id: String, requestId: String, kind: String, body: Map<*, *>,
    ): Map<String, Any?> = withContext(Dispatchers.IO) {
        val active = grants
        val generation = epoch()
        fun checkLease() {
            check(generation >= 0 && generation == epoch() && active === grants)
            check(RemoteComputerLink.activeComputerId(activity) == null)
            check(approved(id, requestId, kind, body))
        }
        checkLease()
        val result = when (kind) {
            "clipboard.offer", "clipboard.read" -> withContext(Dispatchers.Main.immediate) {
                check(activity is Activity && activity.hasWindowFocus() && !activity.isFinishing && !activity.isDestroyed)
                val clipboard = requireNotNull(activity.getSystemService(ClipboardManager::class.java))
                if (kind == "clipboard.offer") {
                    require(body.keys == setOf("text"))
                    val text = PhoneRelayFileGrants.checkedText(body["text"])
                    val clip = ClipData.newPlainText("Moze", text)
                    clip.description.extras = PersistableBundle().apply {
                        putBoolean(SENSITIVE, true)
                    }
                    checkLease()
                    clipboard.setPrimaryClip(clip)
                    mapOf("accepted" to true)
                } else {
                    require(body.isEmpty())
                    checkLease()
                    val clip = requireNotNull(clipboard.primaryClip)
                    check(clip.itemCount == 1 && clip.description.extras?.getBoolean(SENSITIVE) != true)
                    val item = clip.getItemAt(0)
                    // Never coerce an Intent, content URI or HTML reference into readable bytes.
                    check(item.uri == null && item.intent == null)
                    mapOf("text" to PhoneRelayFileGrants.checkedText(item.text?.toString()))
                }
            }
            "file.list", "file.read", "file.write" -> {
                val workspace = existingWorkspace(activity)
                active.execute(id, generation, workspace, activity.cacheDir.canonicalFile, kind, body) {
                    // The native lease includes local workspace id and creation date.
                    checkLease()
                    check(existingWorkspace(activity) == workspace)
                }.also {
                    if (kind == "file.write") runCatching { SurfacesState.refreshFiles(force = true) }
                }
            }
            else -> error("invalid_operation")
        }
        checkLease()
        result
    }

    companion object {
        private const val SENSITIVE = "android.content.extra.IS_SENSITIVE"

        // WorkspaceStore.active() seeds AGENTS.md and creates a default workspace.
        // A browse request must not initialize, migrate or repair personal files.
        internal fun existingWorkspace(activity: android.content.Context): File {
            // Android may alias /data/data to /data/user/0. Normalize only
            // the OS-owned anchor, never a user-selectable child.
            val root = File(activity.filesDir.canonicalFile, "workspaces")
            check(root.isDirectory && root.canonicalFile == root && !Files.isSymbolicLink(root.toPath()))
            val index = File(root, ".workspaces.json")
            check(index.isFile && index.canonicalFile == index && index.length() in 1L..1_048_576L)
            val settings = JSONObject(index.readText())
            val id = settings.opt("activeId") as String
            require(id.matches(Regex("[a-zA-Z0-9_-]{1,128}")))
            val all = settings.getJSONArray("workspaces")
            check((0 until all.length()).count { all.optJSONObject(it)?.opt("id") == id } == 1)
            val dir = File(root, id)
            check(dir.parentFile == root && dir.canonicalFile == dir && dir.isDirectory)
            return dir
        }

        internal fun table() = PhoneRelayFileGrants(
            singleLink = { Os.lstat(it.path).st_nlink == 1L },
            pin = ::pin,
        )

        // Open first, verify the opened inode, then perform IO relative to this
        // descriptor. No reopening a peer-selected pathname after validation.
        private fun pin(file: File, expectedKey: Any, directory: Boolean): PhoneRelayFileGrants.Pinned {
            val fd = Os.open(file.path,
                OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK or OsConstants.O_CLOEXEC, 0)
            val descriptor = try { ParcelFileDescriptor.dup(fd) } finally { Os.close(fd) }
            try {
                val stat = Os.fstat(descriptor.fileDescriptor)
                if (directory) check(OsConstants.S_ISDIR(stat.st_mode))
                else check(OsConstants.S_ISREG(stat.st_mode) && stat.st_nlink == 1L)
                val alias = File("/proc/self/fd/${descriptor.fd}")
                val opened = Files.readAttributes(alias.toPath(), BasicFileAttributes::class.java)
                check(opened.fileKey() == expectedKey && opened.isDirectory == directory)
                return PhoneRelayFileGrants.Pinned(alias) { descriptor.close() }
            } catch (failure: Exception) {
                descriptor.close()
                throw failure
            }
        }
    }
}
