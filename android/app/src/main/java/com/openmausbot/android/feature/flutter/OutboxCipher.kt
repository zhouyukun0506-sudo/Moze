package com.openmausbot.android.feature.flutter

import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The stored scope is authenticated, not derived from a Dart-supplied path. */
internal object OutboxCipher {
    const val MAX_BYTES = 262144
    private const val IV_BYTES = 12
    const val OVERHEAD = IV_BYTES + 16

    fun hash(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256")
        .digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }

    fun identity(scope: Map<*, *>, pairing: String): String {
        require(scope.keys == setOf("deviceId","grantId","botId","threadId"))
        require(scope["grantId"] == "paired-mac")
        require(pairing.matches(Regex("[a-f0-9]{64}")))
        val parts = listOf("deviceId","botId","threadId").map {
            (scope[it] as String).also { v -> require(Regex("[A-Za-z0-9_-]{1,128}").matches(v)) }
        }
        return hash((listOf("outbox-501",pairing) + parts).joinToString(":").toByteArray())
    }

    fun seal(key: SecretKey, id: String, plaintext: ByteArray): ByteArray {
        require(plaintext.size in 1..MAX_BYTES)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE,key)
        check(cipher.iv.size == IV_BYTES)
        cipher.updateAAD(id.toByteArray(Charsets.UTF_8))
        return cipher.iv + cipher.doFinal(plaintext)
    }

    fun open(key: SecretKey, id: String, envelope: ByteArray): ByteArray {
        require(envelope.size in (OVERHEAD+1)..(MAX_BYTES+OVERHEAD))
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE,key,GCMParameterSpec(128,envelope,0,IV_BYTES))
        cipher.updateAAD(id.toByteArray(Charsets.UTF_8))
        return cipher.doFinal(envelope, IV_BYTES, envelope.size - IV_BYTES)
    }
}
