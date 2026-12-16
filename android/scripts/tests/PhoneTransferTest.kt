package com.openmausbot.android.feature.flutter

import java.util.Base64
import javax.crypto.KeyGenerator

fun main() {
    val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
    val pair = "a".repeat(64)
    val scope = mapOf("deviceId" to "Mac_1", "grantId" to "paired-mac", "botId" to "bot", "threadId" to "t")
    val id = OutboxCipher.identity(scope, pair)
    val changed = OutboxCipher.identity(scope, "b".repeat(64))
    check(id != changed && id.length == 64 && !id.contains("Mac_1"))
    fun fail(body: () -> Unit) { check(runCatching { body() }.isFailure) }
    fail { OutboxCipher.identity(scope + ("deviceId" to "../mac"),pair) }
    fail { OutboxCipher.identity(scope + ("other" to "t"),pair) }
    fail { OutboxCipher.identity(scope + ("grantId" to ""),pair) }
    fail { OutboxCipher.identity(scope, "") }
    val message = "中文 synthetic message".toByteArray()
    val envelope = OutboxCipher.seal(key, id, message)
    check(OutboxCipher.open(key,id,envelope).contentEquals(message))
    check(!OutboxCipher.seal(key,id,message).contentEquals(envelope))
    check(!envelope.toString(Charsets.UTF_8).contains("synthetic message"))
    fail { OutboxCipher.open(key,changed,envelope) }
    fail { OutboxCipher.open(KeyGenerator.getInstance("AES").generateKey(),id,envelope) }
    fail { OutboxCipher.open(key,id,envelope.drop(1).toByteArray()) }
    fail { OutboxCipher.seal(key,id,ByteArray(262145)) }
    fail { OutboxCipher.seal(key,id,ByteArray(0)) }
    envelope[14] = (envelope[14].toInt() xor 1).toByte()
    fail { OutboxCipher.open(key,id,envelope) }
    println("PASS Kotlin/JVM outbox: SHA-256 scope, wrong key/peer, tamper, bounds, random IV")
    var now = 1234L
    val vault = PhoneShareVault { now }
    val jpeg = byteArrayOf(-1,-40,-1,-32,0,2,-1,-39)
    val thumb = jpeg.copyOf()
    val photo = jpeg.copyOf()
    val selected = listOf(photo to thumb)
    val epoch = vault.replace("Mac_1",pair,selected)
    photo.fill(0); thumb.fill(0)
    check(vault.recent("Mac_1",changed).isEmpty())
    check(vault.recent("Mac_2",pair).isEmpty())
    val first = vault.recent("Mac_1",pair).single()
    check(first.keys == setOf("id","data") && Base64.getDecoder().decode(first["data"]).contentEquals(jpeg))
    val ref = first.getValue("id")
    fail { vault.consume("Mac_2",pair,ref) }
    fail { vault.consume("Mac_1",changed,ref) }
    val read = vault.consume("Mac_1",pair,ref)
    check(read.second.contentEquals(jpeg) && read.first == epoch)
    fail { vault.consume("Mac_1",pair,ref) }
    vault.checkLive("Mac_1",pair,epoch)
    val newer = vault.replace("Mac_1",pair,listOf(jpeg to jpeg))
    vault.clear("Mac_1",epoch)
    vault.checkLive("Mac_1",pair,newer)
    fail { vault.checkLive("Mac_1",pair,epoch) }
    fail { vault.replace("Mac_1",pair,List(7){ jpeg to jpeg }) }
    fail { vault.replace("Mac_1",pair,listOf(jpeg to ByteArray(16385))) }
    fail { vault.replace("Mac_1",pair,listOf(ByteArray(262145) to jpeg)) }
    val exif = jpeg.clone().apply { this[3]=0xe1.toByte() }
    fail { vault.replace("Mac_1",pair,listOf(exif to jpeg)) }
    fail { vault.replace("Mac_1",pair,listOf(jpeg to exif)) }
    now += PhoneShareVault.LIFE
    check(vault.recent("Mac_1",pair).isEmpty())
    fail { vault.checkLive("Mac_1",pair,newer) }
    val again = vault.replace("Mac_1",pair, List(6){ jpeg to jpeg })
    check(vault.recent("Mac_1",pair).map { it.getValue("id") }.distinct().size == 6)
    vault.clear("Mac_1")
    fail { vault.checkLive("Mac_1",pair,again) }
    println("PASS Kotlin/JVM photo lease: memory copy, one-time use, pairing, bounds, APP1, expiry, revoke, stale timer")
}
