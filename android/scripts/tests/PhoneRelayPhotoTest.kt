package com.openmausbot.android.feature.flutter

import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import java.util.Base64
import javax.imageio.ImageIO

/** Synthetic JPEGs only. This exercises the shared state/release code, not CameraX. */
fun main() {
    val jpeg = ByteArrayOutputStream().also { output ->
        val fixture = BufferedImage(64, 64, BufferedImage.TYPE_INT_RGB)
        for (x in 0..63) for (y in 0..63) fixture.setRGB(x, y, (x shl 16) or (y shl 8) or 203)
        check(ImageIO.write(fixture, "jpg", output))
    }.toByteArray()
    fun rejects(name: String, action: () -> Unit) {
        check(runCatching(action).isFailure) { name }
    }
    val review = PhonePhotoReview()
    rejects("send before shutter") { review.send {} }
    rejects("skip shutter") { review.preview(jpeg) }
    review.shutter()
    rejects("repeated shutter") { review.shutter() }
    rejects("send before preview") { review.send {} }
    rejects("oversized") {
        review.preview(jpeg.copyOf(262145).also { it[it.lastIndex - 1] = -1; it[it.lastIndex] = -39 })
    }
    rejects("exif marker") {
        review.preview(jpeg.copyOfRange(0, 2) + byteArrayOf(-1, -31, 0, 4, 1, 2) + jpeg.copyOfRange(2, jpeg.size))
    }
    rejects("truncated") { review.preview(jpeg.copyOf(jpeg.size - 3)) }
    review.preview(jpeg)
    review.retake()
    rejects("previous photo after retake") { review.send {} }
    review.shutter()
    val mutable = jpeg.clone()
    review.preview(mutable)
    mutable.fill(0)
    var calls = 0
    val sent = review.send { calls++ }
    check(calls == 2 && sent.keys == setOf("name", "data"))
    check((sent["name"] as String).matches(Regex("Moze-[a-f0-9-]{36}\\.jpg")))
    check(Base64.getDecoder().decode(sent["data"] as String).contentEquals(jpeg))
    rejects("replay") { review.send {} }
    for (cancel in listOf(false, true)) {
        val request = PhonePhotoReview()
        request.shutter()
        request.preview(jpeg)
        if (cancel) request.close()
        else rejects("lease changed") { request.send { error("lease revoked") } }
        rejects("send after revocation or background") { request.send {} }
    }
    println("PASS JVM synthetic photo: shutter, preview, retake, exact reviewed bytes, APP1/size, revoke, cancel, replay")
}
