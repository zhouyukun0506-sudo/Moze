package com.openmausbot.android

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.github.muntashirakon.adb.AbsAdbConnectionManager
import io.github.muntashirakon.adb.AdbStream
import io.github.muntashirakon.adb.android.AdbMdns
import org.conscrypt.Conscrypt
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.math.BigInteger
import java.net.InetAddress
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.ProtectionDomain
import java.security.SecureRandom
import java.security.Security
import java.security.Signature
import java.security.cert.Certificate
import java.security.cert.CertificateFactory
import java.security.spec.EncodedKeySpec
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Base64
import java.util.Calendar
import java.util.Date
import java.util.GregorianCalendar
import java.util.TimeZone
import java.util.concurrent.TimeUnit

/**
 * Milestone 12 Part 4: optional Wireless Debugging client.
 *
 * Purely opt-in (Control Center section "Wireless Debugging Virtual
 * Display"): pairs with this phone's own adbd over loopback / the local
 * interface using [AdbMdns] discovery + a 6-digit pairing code, then opens
 * shell streams used to run [ShellDisplayDaemon] (the shell-hosted controlled
 * VirtualDisplay, which needs the shell UID's display permissions).
 *
 * Extends [AbsAdbConnectionManager] (libadb-android 3.1.1): the RSA key pair
 * persists in `filesDir/adb-keys/`, the TLS layer uses the bundled Conscrypt
 * provider (installed at position 1 exactly once), and every shell command is
 * a plain `shell:` stream.
 */
class AdbShellManager private constructor(private val appContext: Context) : AbsAdbConnectionManager() {

    private var privateKey: PrivateKey? = null
    private var certificate: Certificate? = null

    init {
        setApi(Build.VERSION.SDK_INT)
        setTimeout(10, TimeUnit.SECONDS)
    }

    // -------------------------------------------------- AbsAdbConnectionManager

    override fun getPrivateKey(): PrivateKey = privateKey ?: throw IllegalStateException("ADB key pair is not loaded.")

    override fun getCertificate(): Certificate = certificate ?: throw IllegalStateException("ADB key pair is not loaded.")

    override fun getDeviceName(): String = "OpenMausBot"

    // ---------------------------------------------------------------- state

    val keysDir: File get() = File(appContext.filesDir, "adb-keys")

    /** Paired = the persisted key pair exists (adbd trusts it after pairing). */
    fun paired(): Boolean = privateKey != null

    fun state(): String {
        return when {
            !paired() -> "Unpaired"
            isConnected() -> if (ShellDisplayClient.activeDisplayId(appContext) > 0) {
                "Virtual Display #${ShellDisplayClient.activeDisplayId(appContext)} active"
            } else {
                "Connected"
            }
            else -> "Paired"
        }
    }

    // --------------------------------------------------------------- setup

    private fun ensureKeys() {
        if (privateKey != null) return
        keysDir.mkdirs()
        val keyFile = File(keysDir, "adb_key.pk8")
        val certFile = File(keysDir, "adb_cert.pem")
        privateKey = readPrivateKey(keyFile)
        certificate = if (keyFile.isFile && certFile.isFile) readCertificate(certFile) else null
        if (privateKey == null || certificate == null) {
            // Generate a fresh 2048-bit RSA key pair + self-signed cert using
            // 100% PUBLIC standard Java APIs only (Signature +
            // CertificateFactory). The previous android.sun.security.x509.*
            // (sun-security-android) path was hidden-API surface and could
            // fail with NoClassDefFoundError on newer Android releases.
            val generator = KeyPairGenerator.getInstance("RSA")
            generator.initialize(2048, SecureRandom.getInstance("SHA1PRNG"))
            val keyPair = generator.generateKeyPair()
            val publicKey = keyPair.public
            privateKey = keyPair.private

            val algorithmName = "SHA512withRSA"
            val notBefore = Date(System.currentTimeMillis() - 3_600_000L)
            val notAfter = capAt2049(System.currentTimeMillis() + 864_000_00L * 8192)
            val der = X509DerEncoder()
            val certDer = der.selfSignedCertificate(
                subjectCn = "OpenMausBot Virtual Display",
                publicKeyEncoded = publicKey.encoded,
                notBefore = notBefore,
                notAfter = notAfter,
                serial = BigInteger(63, SecureRandom()),
                signature = { input ->
                    Signature.getInstance(algorithmName).apply {
                        initSign(privateKey)
                        update(input)
                    }.sign()
                },
            )
            // Parse + verify through the public JCA: a malformed cert would
            // throw right here instead of corrupting the persisted key pair.
            certificate = CertificateFactory.getInstance("X.509")
                .generateCertificate(certDer.inputStream())
            certificate!!.verify(publicKey)
            writePrivateKey(keyFile, privateKey!!)
            writeCertificate(certFile, certificate!!)
        }
    }

    /** UTCTime can only encode years 1950-2049; cap the validity there. */
    private fun capAt2049(epochMs: Long): Date {
        val cap = GregorianCalendar(2049, Calendar.DECEMBER, 31, 23, 59, 59)
        cap.timeZone = TimeZone.getTimeZone("UTC")
        return Date(minOf(epochMs, cap.timeInMillis))
    }

    // ------------------------------------------------------------ pairing

    /** Pair with host:port using the 6-digit code from Wireless Debugging. */
    fun pairWith(host: String, port: Int, code: String): Boolean {
        ensureKeys()
        val digits = code.filter { it.isDigit() }
        if (digits.length != 6) throw IllegalArgumentException("The pairing code must be exactly 6 digits.")
        return try {
            pair(host, port, digits)
        } finally {
            // libadb closes the pairing TLS connection itself; make sure our
            // data connection state stays consistent.
            if (isConnected()) disconnect()
        }
    }

    /** Auto-discover `_adb-tls-pairing._tcp` and return host+port, or null. */
    fun discoverPairing(timeoutMs: Long): Pair<InetAddress, Int>? =
        discover(AdbMdns.SERVICE_TYPE_TLS_PAIRING, timeoutMs)

    /** Auto-discover `_adb-tls-connect._tcp` and return host+port, or null. */
    fun discoverConnect(timeoutMs: Long): Pair<InetAddress, Int>? =
        discover(AdbMdns.SERVICE_TYPE_TLS_CONNECT, timeoutMs)

    private fun discover(serviceType: String, timeoutMs: Long): Pair<InetAddress, Int>? {
        val latch = java.util.concurrent.CountDownLatch(1)
        var found: Pair<InetAddress, Int>? = null
        val mdns = AdbMdns(appContext, serviceType) { address, port ->
            if (address != null && port > 0) {
                found = address to port
                latch.countDown()
            }
        }
        mdns.start()
        try {
            latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
        } finally {
            try {
                mdns.stop()
            } catch (_: Throwable) {
            }
        }
        return found
    }

    /** Connects to adbd (auto-discovered or explicit port). */
    fun connectTo(port: Int): Boolean {
        ensureKeys()
        if (isConnected()) return true
        return try {
            if (!connect(port)) {
                // connect(port) returns false when already connected; retry on
                // the discovered TLS connect port as a fallback.
                val discovered = discoverConnect(3_000)
                if (discovered != null) connect(discovered.first.hostAddress ?: "127.0.0.1", discovered.second) else false
            } else {
                true
            }
        } catch (t: Throwable) {
            throw IllegalStateException("ADB connect failed: ${t.message ?: t.javaClass.simpleName}")
        }
    }

    // --------------------------------------------------------------- shell

    /**
     * Runs one shell command and returns its output. Blocks until the
     * command exits (bounded), so use [startDetached] for daemons.
     */
    fun shellOutput(command: String, timeoutMs: Long = 15_000): String {
        val stream = openStream("shell:$command")
        stream.use { s ->
            val out = StringBuilder()
            val input = s.openInputStream()
            val buffer = ByteArray(8 * 1024)
            val deadline = System.currentTimeMillis() + timeoutMs
            while (System.currentTimeMillis() < deadline) {
                if (s.isClosed && input.available() <= 0) break
                val n = try {
                    input.read(buffer)
                } catch (t: Throwable) {
                    break
                }
                if (n > 0) out.append(String(buffer, 0, n, Charsets.UTF_8))
                else if (n < 0) break
                else if (s.isClosed) break
            }
            return out.toString()
        }
    }

    /**
     * Starts a long-running command (the ShellDisplayDaemon) detached from
     * the shell session: nohup + background + fd redirect, then the stream
     * closes without killing the child.
     */
    fun startDetached(command: String): Boolean {
        val stream = openStream("shell:")
        stream.use { s ->
            val output = s.openOutputStream()
            val script = "nohup $command >/dev/null 2>&1 &\nexit\n"
            output.write(script.toByteArray(Charsets.UTF_8))
            output.flush()
            // Give adbd a moment to hand the child to init's shell secontext.
            try {
                Thread.sleep(400)
            } catch (_: InterruptedException) {
            }
        }
        return true
    }

    fun closeConnection() {
        try {
            disconnect()
        } catch (_: Throwable) {
        }
    }

    // ------------------------------------------------------------------ io

    private fun readPrivateKey(file: File): PrivateKey? {
        if (!file.isFile) return null
        FileInputStream(file).use { input ->
            val spec = PKCS8EncodedKeySpec(input.readBytes())
            return KeyFactory.getInstance("RSA").generatePrivate(spec)
        }
    }

    private fun readCertificate(file: File): Certificate? {
        if (!file.isFile) return null
        FileInputStream(file).use { input ->
            return CertificateFactory.getInstance("X.509").generateCertificate(input)
        }
    }

    private fun writePrivateKey(file: File, key: PrivateKey) {
        FileOutputStream(file).use { it.write(key.encoded) }
    }

    private fun writeCertificate(file: File, cert: Certificate) {
        FileOutputStream(file).use { output ->
            val pem = Base64
                .getMimeEncoder(64, "\n".toByteArray())
                .encodeToString(cert.encoded)
            output.write(
                ("-----BEGIN CERTIFICATE-----\n$pem\n-----END CERTIFICATE-----\n").toByteArray(Charsets.UTF_8),
            )
        }
    }

    companion object {
        private const val TAG = "OMB-AdbShell"

        @Volatile private var instance: AdbShellManager? = null

        /**
         * Lazily builds the singleton and installs the Conscrypt provider at
         * position 1 (idempotent). Called on worker threads only.
         */
        fun get(context: Context): AdbShellManager {
            instance?.let { return it }
            synchronized(AdbShellManager::class.java) {
                instance?.let { return it }
                try {
                    if (Security.getProvider("Conscrypt") == null) {
                        Security.insertProviderAt(Conscrypt.newProvider(), 1)
                    }
                } catch (t: Throwable) {
                    android.util.Log.w(TAG, "Conscrypt provider install failed", t)
                }
                val manager = AdbShellManager(context.applicationContext)
                try {
                    manager.ensureKeys()
                } catch (t: Throwable) {
                    android.util.Log.e(TAG, "ADB key generation failed", t)
                    throw IllegalStateException("ADB key pair generation failed: ${t.message}")
                }
                instance = manager
                return manager
            }
        }

        fun peek(): AdbShellManager? = instance
    }
}

/**
 * Minimal ASN.1 DER encoder that mints a v3 self-signed X.509 certificate
 * (RFC 5280) with 100% public standard Java APIs: the caller signs the
 * TBSCertificate via [java.security.Signature] (e.g. "SHA512withRSA") and the
 * result is parsed back through [java.security.cert.CertificateFactory]. This
 * replaces the former android.sun.security.x509.* (sun-security-android)
 * path, which was hidden-API surface on newer Android releases.
 */
private class X509DerEncoder {

    /** OID sha512WithRSAEncryption (RFC 8017). */
    private val sha512WithRsaOid = "1.2.840.113549.1.1.13"

    fun selfSignedCertificate(
        subjectCn: String,
        publicKeyEncoded: ByteArray,
        notBefore: Date,
        notAfter: Date,
        serial: BigInteger,
        signature: (ByteArray) -> ByteArray,
    ): ByteArray {
        val sigAlgId = sequence(oid(sha512WithRsaOid), nullParams())
        val name = sequence(setOf(sequence(oid("2.5.4.3"), utf8(subjectCn))))
        val validity = sequence(utcTime(notBefore), utcTime(notAfter))
        // SubjectKeyIdentifier (RFC 5280 4.2.1.2): SHA-1 over the
        // subjectPublicKey BIT STRING content (without the unused-bits byte).
        val ski = MessageDigest.getInstance("SHA-1").digest(publicKeyBitString(publicKeyEncoded))
        val extensions = sequence(
            // extnValue = OCTET STRING wrapping the DER SubjectKeyIdentifier.
            sequence(oid("2.5.29.14"), octetString(octetString(ski))),
        )
        val tbs = sequence(
            explicit(0xA0, integer(BigInteger.valueOf(2))), // version: v3
            integer(serial),
            sigAlgId,
            name, // issuer
            validity,
            name, // subject
            publicKeyEncoded, // SubjectPublicKeyInfo (KeyPair.public.encoded)
            explicit(0xA3, extensions), // [3] EXPLICIT Extensions
        )
        return sequence(tbs, sigAlgId, bitString(signature(tbs)))
    }

    // ------------------------------------------------------------- DER core

    private fun length(size: Int): ByteArray = when {
        size < 0x80 -> byteArrayOf(size.toByte())
        size < 0x100 -> byteArrayOf(0x81.toByte(), size.toByte())
        else -> byteArrayOf(0x82.toByte(), (size ushr 8).toByte(), size.toByte())
    }

    private fun der(tag: Int, content: ByteArray): ByteArray =
        byteArrayOf(tag.toByte()) + length(content.size) + content

    private fun sequence(vararg parts: ByteArray): ByteArray = der(0x30, parts.concat())

    private fun setOf(vararg parts: ByteArray): ByteArray = der(0x31, parts.concat())

    private fun explicit(tag: Int, content: ByteArray): ByteArray = der(tag, content)

    private fun integer(value: BigInteger): ByteArray = der(0x02, value.toByteArray())

    private fun octetString(content: ByteArray): ByteArray = der(0x04, content)

    private fun bitString(content: ByteArray): ByteArray = der(0x03, byteArrayOf(0) + content)

    private fun nullParams(): ByteArray = der(0x05, ByteArray(0))

    private fun utf8(value: String): ByteArray = der(0x0C, value.toByteArray(Charsets.UTF_8))

    private fun utcTime(date: Date): ByteArray {
        val format = java.text.SimpleDateFormat("yyMMddHHmmss'Z'", java.util.Locale.US)
        format.timeZone = TimeZone.getTimeZone("UTC")
        return der(0x17, format.format(date).toByteArray(Charsets.US_ASCII))
    }

    private fun oid(dotted: String): ByteArray {
        val arcs = dotted.split('.').map { it.toInt() }
        val out = mutableListOf<Byte>()
        // Base-128 body, MSB first: continuation bit (0x80) on every byte
        // except the last. (First arc byte 40*a+b is < 120 for every OID
        // this class emits, so it is always a single byte.)
        fun pushArc(value: Int) {
            val stack = mutableListOf<Byte>()
            var v = value
            stack += (v and 0x7f).toByte()
            v = v ushr 7
            while (v > 0) {
                stack += ((v and 0x7f) or 0x80).toByte()
                v = v ushr 7
            }
            for (index in stack.indices.reversed()) out += stack[index]
        }
        out += ((arcs[0] * 40 + arcs[1]) and 0x7f).toByte()
        for (arc in arcs.drop(2)) pushArc(arc)
        return der(0x06, out.toByteArray())
    }

    private fun Array<out ByteArray>.concat(): ByteArray {
        var size = 0
        for (part in this) size += part.size
        val out = ByteArray(size)
        var offset = 0
        for (part in this) {
            part.copyInto(out, offset)
            offset += part.size
        }
        return out
    }

    /** Returns [contentStart, contentLength] of the TLV whose TAG sits at [tagOffset]. */
    private fun tlvContent(bytes: ByteArray, tagOffset: Int): IntArray {
        val first = bytes[tagOffset + 1].toInt() and 0xff // length byte
        if (first < 0x80) return intArrayOf(tagOffset + 2, first)
        val count = first and 0x7f
        var value = 0
        for (i in 1..count) value = (value shl 8) or (bytes[tagOffset + 1 + i].toInt() and 0xff)
        return intArrayOf(tagOffset + count + 2, value)
    }

    /** Raw content of the subjectPublicKey BIT STRING inside an encoded SPKI. */
    private fun publicKeyBitString(spk: ByteArray): ByteArray {
        val outer = tlvContent(spk, 0) // outer SEQUENCE, tag at 0
        val alg = tlvContent(spk, outer[0]) // AlgorithmIdentifier, tag at content start
        val algEnd = alg[0] + alg[1]
        val bit = tlvContent(spk, algEnd) // BIT STRING, tag after the algId
        require(spk[algEnd].toInt() == 0x03) { "Unexpected SPKI layout: expected BIT STRING." }
        require(spk[bit[0]].toInt() == 0) { "Unexpected SPKI unused bits." }
        return spk.copyOfRange(bit[0] + 1, bit[0] + bit[1])
    }
}
