package com.openmausbot.android.feature.flutter

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import androidx.lifecycle.lifecycleScope
import com.openmausbot.android.RemoteComputerLink
import com.openmausbot.android.SecureCredentialStore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.file.Files
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal object MozeOutbox {
    private const val ALIAS = "app.moze.android.relay-outbox-v1"

    /** Read the existing local pairing, without a network probe or pairing writes.
     * A missing pin, expired pairing or changing the active device fences retries. */
    internal fun pairing(context: Context, id: String): String {
        require(Regex("[A-Za-z0-9_-]{1,128}").matches(id))
        val records = JSONArray(context.getSharedPreferences("moze_remote_computers", Context.MODE_PRIVATE)
            .getString("records", "[]") ?: "[]")
        val row = (0 until records.length()).mapNotNull { records.optJSONObject(it) }.single { it.opt("id") == id }
        val peer = row.getString("deviceId")
        val pin = row.getString("fp")
        val at = row.getLong("pairedAt")
        val credential = SecureCredentialStore(context).get("remote.computer.$id")
        require(at > 0 && peer.matches(Regex("[a-zA-Z0-9_-]{1,128}")) &&
            pin.matches(Regex("[a-fA-F0-9]{64}")) && !credential.isNullOrEmpty())
        return OutboxCipher.hash(listOf(id,peer,pin,at.toString(),credential)
            .joinToString("") { "${it.length}:$it" }.toByteArray())
    }

    private fun scopeKey(context: Context, scope: Map<*, *>): String {
        val device = scope["deviceId"] as String
        require(RemoteComputerLink.activeComputerId(context) == device)
        return OutboxCipher.identity(scope,pairing(context,device))
    }

    fun verifySend(context: Context, args: Map<*, *>) {
        val scope = args["outboxScope"] as Map<*, *>
        require(args["sendWorkspace"] == "mac:" + scope["deviceId"] &&
            args["botId"] == scope["botId"] && args["threadId"] == scope["threadId"] &&
            args["groupId"] == "" && args["outboxStorageId"] == scopeKey(context,scope))
        require(Regex("moze_[a-f0-9]{64}").matches(args["sendId"] as String))
    }

    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(ALIAS,null) as? SecretKey)?.let { return it }
        check(create)
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(ALIAS,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
        }.generateKey()
    }

    @Synchronized private fun transact(context: Context, method: String, args: Map<*, *>): Any {
        val scope = args["scope"] as Map<*, *>
        val id = scopeKey(context,scope)
        val directory = File(context.noBackupFilesDir.canonicalFile, "relay-outbox-v1")
        val file = File(directory, id)
        val backup = File(directory, "$id.bak")
        // AtomicFile can touch both legacy .bak and current .new sidecars.
        // Reject dangling links too; exists() alone follows the link.
        fun checkPaths() {
            require(directory.canonicalFile == directory && !Files.isSymbolicLink(directory.toPath()))
            for (child in listOf(file, backup, File(directory, "$id.new"))) {
                require(child.parentFile == directory && !Files.isSymbolicLink(child.toPath()) &&
                    child.canonicalFile == child && (!child.exists() || child.isFile))
            }
        }
        checkPaths()
        val record = AtomicFile(file)
        var rev = ""
        var old: String? = null
        if (file.exists() || backup.exists()) {
            for (f in listOf(file,backup)) {
                if (f.exists()) require(f.canonicalFile == f.absoluteFile && f.isFile &&
                    f.length() <= OutboxCipher.MAX_BYTES + OutboxCipher.OVERHEAD)
            }
            val envelope = record.readFully()
            old = OutboxCipher.open(key(false), id, envelope).toString(Charsets.UTF_8)
            rev = OutboxCipher.hash(envelope)
        }
        if (method == "readRelayOutbox") return mapOf("storageId" to id,"rev" to rev,"value" to old)
        require(method == "writeRelayOutbox" && args["storageId"] == id && args["expected"] == rev &&
            args.containsKey("value"))
        if (args["value"] == null) {
            checkPaths()
            if (old != null) record.delete()
            check(!file.exists() && !backup.exists())
            return ""
        }
        val value = args["value"] as String
        require(value.length in 1..OutboxCipher.MAX_BYTES)
        val parsed = JSONObject(value)
        require(parsed.getInt("v") == 1 && parsed.getString("storageId") == id &&
            parsed.getJSONArray("items").length() in 1..24)
        val encoded = OutboxCipher.seal(key(old == null),id,value.toByteArray(Charsets.UTF_8))
        check(directory.isDirectory || directory.mkdirs())
        check(scopeKey(context,scope) == id)
        checkPaths()
        val out = record.startWrite()
        try {
            out.write(encoded)
            record.finishWrite(out)
        } catch (e: Exception) {
            record.failWrite(out)
            throw e
        }
        check(record.readFully().contentEquals(encoded))
        return OutboxCipher.hash(encoded)
    }

    fun handle(activity: FlutterHomeActivity, call: MethodCall, result: MethodChannel.Result) {
        activity.lifecycleScope.launch {
            try {
                result.success(withContext(Dispatchers.IO) {
                    transact(activity.applicationContext, call.method, call.arguments as Map<*, *>)
                })
            } catch (_: Exception) {
                result.error("relay_outbox_unavailable","The paired outbox is unavailable.",null)
            }
        }
    }
}
