package com.openmausbot.android

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Credentials stay on the device in a Keystore-backed AES/GCM envelope; the
 * database the harnesses read is the server's, so `setCredential` also mirrors
 * the key there through `PUT /api/config`.
 */
class SecureCredentialStore(context: Context) {

    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun put(name: String, value: String) {
        synchronized(lock) {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, secretKey())
            val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
            val packed = ByteArray(cipher.iv.size + encrypted.size)
            System.arraycopy(cipher.iv, 0, packed, 0, cipher.iv.size)
            System.arraycopy(encrypted, 0, packed, cipher.iv.size, encrypted.size)
            prefs.edit().putString(name, Base64.encodeToString(packed, Base64.NO_WRAP)).commit()
        }
    }

    fun get(name: String): String? {
        synchronized(lock) {
            val raw = prefs.getString(name, null) ?: return null
            val packed = try {
                Base64.decode(raw, Base64.NO_WRAP)
            } catch (_: Throwable) {
                prefs.edit().remove(name).commit()
                return null
            }
            if (packed.size <= IV_BYTES) {
                prefs.edit().remove(name).commit()
                return null
            }
            val iv = packed.copyOfRange(0, IV_BYTES)
            val data = packed.copyOfRange(IV_BYTES, packed.size)
            for (attempt in 0..1) {
                try {
                    val cipher = Cipher.getInstance(TRANSFORMATION)
                    cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(TAG_BITS, iv))
                    return String(cipher.doFinal(data), Charsets.UTF_8)
                } catch (invalidated: KeyPermanentlyInvalidatedException) {
                    Log.w(TAG, "Keystore key permanently invalidated for $name: ${invalidated.message}")
                    cachedKey = null
                    prefs.edit().remove(name).commit()
                    return null
                } catch (t: Throwable) {
                    cachedKey = null
                    if (attempt == 1) {
                        // Never purge ciphertext on a transient Keystore failure; log and return null.
                        Log.w(TAG, "Failed to decrypt $name: ${t.javaClass.simpleName}: ${t.message}")
                        return null
                    }
                }
            }
            return null
        }
    }

    fun remove(name: String) {
        synchronized(lock) {
            prefs.edit().remove(name).commit()
        }
    }

    private fun secretKey(): SecretKey {
        cachedKey?.let { return it }
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (keyStore.getEntry(ALIAS, null) as? KeyStore.SecretKeyEntry)?.let {
            cachedKey = it.secretKey
            return it.secretKey
        }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey().also { cachedKey = it }
    }

    private companion object {
        const val TAG = "SecureCredentialStore"
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val ALIAS = "openmausbot.android.credentials"
        const val PREFS = "omb_secure_credentials"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
        const val TAG_BITS = 128
        val lock = Any()
        @Volatile var cachedKey: SecretKey? = null
    }
}
