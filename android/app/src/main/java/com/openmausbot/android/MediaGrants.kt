package com.openmausbot.android

/**
 * Display-only permission snapshot, never a file-read capability.
 * A selected-media grant says nothing about access to an arbitrary path.
 */
internal data class MediaGrants(
    val images: Boolean = false,
    val videos: Boolean = false,
    val audio: Boolean = false,
    val selectedVisual: Boolean = false,
    val legacy: Boolean = false,
) {
    fun labels(): List<String> = buildList {
        if (legacy) add("Legacy shared storage")
        if (images) add("Photos")
        if (videos) add("Videos")
        if (audio) add("Audio")
        if (selectedVisual && (!images || !videos)) add("Selected photos/videos only")
    }

    companion object {
        fun read(sdk: Int, held: (String) -> Boolean) =
            if (sdk < 33) MediaGrants(legacy = held("READ_EXTERNAL_STORAGE")) else MediaGrants(
                images = held("READ_MEDIA_IMAGES"),
                videos = held("READ_MEDIA_VIDEO"),
                audio = held("READ_MEDIA_AUDIO"),
                selectedVisual = sdk >= 34 && held("READ_MEDIA_VISUAL_USER_SELECTED"),
            )
    }
}
