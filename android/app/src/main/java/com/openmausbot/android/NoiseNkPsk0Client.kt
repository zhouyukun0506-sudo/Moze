package com.openmausbot.android

import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.interfaces.ECPrivateKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Pure JDK/Android implementation of `Noise_NKpsk0_P256_AESGCM_SHA256`
 * wire-compatible with `upstream/companion/src/e2e/noise.ts`.
 */
object NoiseNkPsk0Client {
    const val PROTOCOL_NAME = "Noise_NKpsk0_P256_AESGCM_SHA256"
    const val PUBLIC_KEY_BYTES = 65
    const val PRIVATE_KEY_BYTES = 32
    const val PSK_BYTES = 32
    const val TAG_BYTES = 16
    const val CONN_BYTES = 16
    const val MAX_RECORD_BYTES = 65_535
    const val MAX_RECORD_PLAINTEXT = MAX_RECORD_BYTES - TAG_BYTES
    const val MAX_HANDSHAKE_PAYLOAD = 512
    const val MAX_HANDSHAKE_MESSAGE = PUBLIC_KEY_BYTES + MAX_HANDSHAKE_PAYLOAD + TAG_BYTES
    const val NONCE_LIMIT = 1L shl 32

    const val TRANSPORT_RELAY: Byte = 0x01
    const val TRANSPORT_DIRECT: Byte = 0x02

    class NoiseException(val reason: String) : RuntimeException("e2e: $reason")

    class EcKeyPair(val privateKey: ByteArray, val publicKey: ByteArray) {
        override fun toString(): String = "EcKeyPair(redacted)"
    }

    private val ecSpec: ECParameterSpec by lazy {
        val params = AlgorithmParameters.getInstance("EC")
        params.init(ECGenParameterSpec("secp256r1"))
        params.getParameterSpec(ECParameterSpec::class.java)
    }

    private val keyFactory: KeyFactory by lazy { KeyFactory.getInstance("EC") }
    private val random = SecureRandom()

    fun prologue(transport: Byte): ByteArray =
        "omb-e2e/1".toByteArray(Charsets.UTF_8) + byteArrayOf(0x00, transport)

    private fun fixed32(value: BigInteger): ByteArray {
        val raw = value.toByteArray()
        return when {
            raw.size == 32 -> raw
            raw.size == 33 && raw[0] == 0.toByte() -> raw.copyOfRange(1, 33)
            raw.size < 32 -> ByteArray(32 - raw.size) + raw
            else -> throw NoiseException("bad_scalar")
        }
    }

    private fun encodeUncompressed(point: ECPoint): ByteArray {
        if (point == ECPoint.POINT_INFINITY) throw NoiseException("bad_point")
        return byteArrayOf(0x04) + fixed32(point.affineX) + fixed32(point.affineY)
    }

    private fun decodeUncompressed(bytes: ByteArray): ECPublicKey {
        if (bytes.size != PUBLIC_KEY_BYTES || bytes[0] != 0x04.toByte()) {
            throw NoiseException("bad_point")
        }
        val x = BigInteger(1, bytes.copyOfRange(1, 33))
        val y = BigInteger(1, bytes.copyOfRange(33, 65))
        return try {
            keyFactory.generatePublic(ECPublicKeySpec(ECPoint(x, y), ecSpec)) as ECPublicKey
        } catch (_: Throwable) {
            throw NoiseException("bad_point")
        }
    }

    fun generateP256KeyPair(): EcKeyPair {
        val kpg = KeyPairGenerator.getInstance("EC")
        kpg.initialize(ECGenParameterSpec("secp256r1"), random)
        val kp = kpg.generateKeyPair()
        val priv = fixed32((kp.private as ECPrivateKey).s)
        val pub = encodeUncompressed((kp.public as ECPublicKey).w)
        return EcKeyPair(priv, pub)
    }

    fun keyPairFromPrivate(privateKey: ByteArray): EcKeyPair {
        if (privateKey.size != PRIVATE_KEY_BYTES) throw NoiseException("bad_private_key")
        val s = BigInteger(1, privateKey)
        if (s <= BigInteger.ZERO || s >= ecSpec.order) throw NoiseException("bad_private_key")
        // Derive public point via KeyPair/Bouncy-free scalar check using ECPrivateKeySpec + ECDH self-check?
        // Standard JDK doesn't expose EC point multiplication directly; use KeyFactory only for known private keys
        // when paired with public key, or generate ephemeral keys via KeyPairGenerator.
        throw NoiseException("private_only_key_derivation_unsupported")
    }

    fun isPublicKey(bytes: ByteArray): Boolean = try {
        decodeUncompressed(bytes)
        true
    } catch (_: Throwable) {
        false
    }

    fun dh(privateKey: ByteArray, peerPublic: ByteArray): ByteArray {
        if (privateKey.size != PRIVATE_KEY_BYTES) throw NoiseException("bad_private_key")
        val s = BigInteger(1, privateKey)
        if (s <= BigInteger.ZERO || s >= ecSpec.order) throw NoiseException("bad_private_key")
        val priv = keyFactory.generatePrivate(ECPrivateKeySpec(s, ecSpec))
        val pub = decodeUncompressed(peerPublic)
        return try {
            val ka = KeyAgreement.getInstance("ECDH")
            ka.init(priv)
            ka.doPhase(pub, true)
            val secret = ka.generateSecret()
            if (secret.size == 32) secret else fixed32(BigInteger(1, secret))
        } catch (_: Throwable) {
            throw NoiseException("bad_point")
        }
    }

    private fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

    private fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(if (key.isEmpty()) ByteArray(32) else key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    /** RFC 5869 HKDF-SHA256 with chainingKey as salt and empty info. */
    fun hkdf(chainingKey: ByteArray, ikm: ByteArray, outputs: Int): List<ByteArray> {
        require(outputs == 2 || outputs == 3)
        val prk = hmacSha256(chainingKey, ikm)
        val t1 = hmacSha256(prk, byteArrayOf(0x01))
        val t2 = hmacSha256(prk, t1 + byteArrayOf(0x02))
        if (outputs == 2) return listOf(t1, t2)
        val t3 = hmacSha256(prk, t2 + byteArrayOf(0x03))
        return listOf(t1, t2, t3)
    }

    private fun nonceBytes(n: Long): ByteArray {
        val buf = ByteBuffer.allocate(12)
        buf.putInt(0)
        buf.putLong(n)
        return buf.array()
    }

    fun aeadSeal(key: ByteArray, n: Long, ad: ByteArray, plaintext: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BYTES * 8, nonceBytes(n)))
        if (ad.isNotEmpty()) cipher.updateAAD(ad)
        return cipher.doFinal(plaintext)
    }

    fun aeadOpen(key: ByteArray, n: Long, ad: ByteArray, ciphertext: ByteArray): ByteArray {
        if (ciphertext.size < TAG_BYTES) throw NoiseException("short_ciphertext")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BYTES * 8, nonceBytes(n)))
        if (ad.isNotEmpty()) cipher.updateAAD(ad)
        return try {
            cipher.doFinal(ciphertext)
        } catch (_: Throwable) {
            throw NoiseException("aead")
        }
    }

    class CipherState(private val key: ByteArray? = null, private var n: Long = 0L) {
        val nonce: Long get() = n
        fun encryptWithAd(ad: ByteArray, plaintext: ByteArray): ByteArray {
            val k = key ?: return plaintext.copyOf()
            if (n >= NONCE_LIMIT) throw NoiseException("nonce_exhausted")
            val out = aeadSeal(k, n, ad, plaintext)
            n += 1
            return out
        }

        fun decryptWithAd(ad: ByteArray, ciphertext: ByteArray): ByteArray {
            val k = key ?: return ciphertext.copyOf()
            if (n >= NONCE_LIMIT) throw NoiseException("nonce_exhausted")
            val out = aeadOpen(k, n, ad, ciphertext)
            n += 1
            return out
        }

        override fun toString(): String = "CipherState(nonce=$n, keyed=${key != null})"
    }

    class RecordCipher(private val state: CipherState) {
        val nonce: Long get() = state.nonce
        fun seal(plaintext: ByteArray): ByteArray {
            if (plaintext.size > MAX_RECORD_PLAINTEXT) throw NoiseException("record_too_large")
            return state.encryptWithAd(ByteArray(0), plaintext)
        }

        fun open(record: ByteArray): ByteArray {
            if (record.size > MAX_RECORD_BYTES) throw NoiseException("record_too_large")
            return state.decryptWithAd(ByteArray(0), record)
        }
    }

    class SessionKeys(
        val send: RecordCipher,
        val receive: RecordCipher,
        val handshakeHash: ByteArray,
    ) {
        override fun toString(): String = "NoiseSessionKeys(sendNonce=${send.nonce}, recvNonce=${receive.nonce})"
    }

    private class SymmetricState(var h: ByteArray, var ck: ByteArray) {
        var cipher = CipherState()

        companion object {
            fun initialize(): SymmetricState {
                val name = PROTOCOL_NAME.toByteArray(Charsets.UTF_8)
                val h = if (name.size <= 32) {
                    name + ByteArray(32 - name.size)
                } else {
                    sha256(name)
                }
                return SymmetricState(h, h.copyOf())
            }
        }

        fun mixHash(data: ByteArray) {
            h = sha256(h + data)
        }

        fun mixKey(ikm: ByteArray) {
            val (nextCk, k) = hkdf(ck, ikm, 2)
            ck = nextCk
            cipher = CipherState(k)
        }

        fun mixKeyAndHash(ikm: ByteArray) {
            val (nextCk, tempH, k) = hkdf(ck, ikm, 3)
            ck = nextCk
            mixHash(tempH)
            cipher = CipherState(k)
        }

        fun encryptAndHash(plaintext: ByteArray): ByteArray {
            val out = cipher.encryptWithAd(h, plaintext)
            mixHash(out)
            return out
        }

        fun decryptAndHash(ciphertext: ByteArray): ByteArray {
            val out = cipher.decryptWithAd(h, ciphertext)
            mixHash(ciphertext)
            return out
        }

        fun split(): Pair<CipherState, CipherState> {
            val (pc, cp) = hkdf(ck, ByteArray(0), 2)
            return CipherState(pc) to CipherState(cp)
        }
    }

    class PhoneHello(
        val message1: ByteArray,
        private val finishFn: (ByteArray) -> SessionKeys,
    ) {
        private var done = false
        fun finish(message2: ByteArray): SessionKeys {
            if (done) throw NoiseException("finished")
            done = true
            return finishFn(message2)
        }
    }

    fun newConn(): ByteArray = ByteArray(CONN_BYTES).also { random.nextBytes(it) }

    fun b64u(bytes: ByteArray): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    fun encodePayload1(conn: ByteArray, app: String = "moze-android"): ByteArray {
        val escapedApp = app.replace("\\", "\\\\").replace("\"", "\\\"")
        return """{"v":1,"conn":"${b64u(conn)}","app":"$escapedApp"}""".toByteArray(Charsets.UTF_8)
    }

    private fun extractPayload2Conn(bytes: ByteArray): Pair<Int?, String?> {
        if (bytes.size > MAX_HANDSHAKE_PAYLOAD) return null to null
        val text = String(bytes, Charsets.UTF_8)
        val vMatch = Regex(""""v"\s*:\s*(\d+)""").find(text)?.groupValues?.get(1)?.toIntOrNull()
        val connMatch = Regex(""""conn"\s*:\s*"([A-Za-z0-9_-]+)"""").find(text)?.groupValues?.get(1)
        return vMatch to connMatch
    }

    fun phoneHello(
        remoteStatic: ByteArray,
        psk: ByteArray,
        transport: Byte,
        payload1: ByteArray,
        expectedConnB64u: String,
        ephemeral: EcKeyPair = generateP256KeyPair(),
    ): PhoneHello {
        if (!isPublicKey(remoteStatic)) throw NoiseException("bad_point")
        if (psk.size != PSK_BYTES) throw NoiseException("bad_psk")
        if (payload1.size > MAX_HANDSHAKE_PAYLOAD) throw NoiseException("payload_too_large")
        val state = SymmetricState.initialize()
        state.mixHash(prologue(transport))
        state.mixHash(remoteStatic)
        state.mixKeyAndHash(psk)
        state.mixHash(ephemeral.publicKey)
        state.mixKey(ephemeral.publicKey)
        state.mixKey(dh(ephemeral.privateKey, remoteStatic))
        val msg1 = ephemeral.publicKey + state.encryptAndHash(payload1)
        return PhoneHello(msg1) { message2 ->
            if (message2.size < PUBLIC_KEY_BYTES + TAG_BYTES || message2.size > MAX_HANDSHAKE_MESSAGE) {
                throw NoiseException("message2_size")
            }
            val re = message2.copyOfRange(0, PUBLIC_KEY_BYTES)
            val ee = dh(ephemeral.privateKey, re)
            state.mixHash(re)
            state.mixKey(re)
            state.mixKey(ee)
            val payload2 = state.decryptAndHash(message2.copyOfRange(PUBLIC_KEY_BYTES, message2.size))
            val (ver, conn) = extractPayload2Conn(payload2)
            if (ver != 1) throw NoiseException("payload2_version")
            if (conn != expectedConnB64u) throw NoiseException("payload2_conn")
            val (pc, cp) = state.split()
            SessionKeys(
                send = RecordCipher(pc),
                receive = RecordCipher(cp),
                handshakeHash = state.h.copyOf(),
            )
        }
    }
}
