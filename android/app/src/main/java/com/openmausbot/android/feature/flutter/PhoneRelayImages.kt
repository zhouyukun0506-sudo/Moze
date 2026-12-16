package com.openmausbot.android.feature.flutter

/** The phone relay carries one small file. Images arrive from macOS already
 * normalized to these formats; verify both extension and magic before using
 * the image upload path instead of treating bytes as a generic file. */
internal object PhoneRelayImages {
    fun mime(name: String, bytes: ByteArray): String? {
        return when (name.substringAfterLast('.', "").lowercase()) {
            "png" -> if (isPng(bytes)) "image/png" else null
            "jpg", "jpeg" -> if (isJpeg(bytes)) "image/jpeg" else null
            "gif" -> if (isGif(bytes)) "image/gif" else null
            "webp" -> if (isWebp(bytes)) "image/webp" else null
            else -> null
        }
    }

    private fun Byte.u(): Int = toInt() and 0xff

    private fun isPng(bytes: ByteArray): Boolean =
        bytes.size >= 8 &&
            bytes[0].u() == 0x89 && bytes[1].u() == 0x50 &&
            bytes[2].u() == 0x4e && bytes[3].u() == 0x47 &&
            bytes[4].u() == 0x0d && bytes[5].u() == 0x0a &&
            bytes[6].u() == 0x1a && bytes[7].u() == 0x0a

    private fun isJpeg(bytes: ByteArray): Boolean =
        bytes.size >= 3 &&
            bytes[0].u() == 0xff && bytes[1].u() == 0xd8 && bytes[2].u() == 0xff

    private fun isGif(bytes: ByteArray): Boolean =
        bytes.size >= 6 &&
            bytes[0].u() == 0x47 && bytes[1].u() == 0x49 && bytes[2].u() == 0x46 &&
            bytes[3].u() == 0x38 && (bytes[4].u() == 0x37 || bytes[4].u() == 0x39) &&
            bytes[5].u() == 0x61

    private fun isWebp(bytes: ByteArray): Boolean =
        bytes.size >= 12 &&
            bytes[0].u() == 0x52 && bytes[1].u() == 0x49 &&
            bytes[2].u() == 0x46 && bytes[3].u() == 0x46 &&
            bytes[8].u() == 0x57 && bytes[9].u() == 0x45 &&
            bytes[10].u() == 0x42 && bytes[11].u() == 0x50
}
