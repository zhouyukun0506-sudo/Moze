package com.openmausbot.android

fun main() {
    val held = mutableSetOf("READ_MEDIA_AUDIO")
    fun now() = MediaGrants.read(34, held::contains)
    check(now().labels() == listOf("Audio"))
    held.add("READ_MEDIA_VISUAL_USER_SELECTED")
    check(now().selectedVisual && !now().videos && !now().images)
    check(!MediaGrants.read(33, held::contains).selectedVisual)
    held.clear()
    check(now().labels().isEmpty())
    held.add("READ_EXTERNAL_STORAGE")
    check(MediaGrants.read(32, held::contains).legacy)
    check(now().labels().isEmpty())
    held.addAll(listOf("READ_MEDIA_IMAGES", "READ_MEDIA_VIDEO"))
    check(now().labels() == listOf("Photos","Videos"))
    println("Media status: audio, selected items, revocation, SDK boundaries and full visual scope passed")
}
