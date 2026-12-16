package com.openmausbot.android.feature.flutter

import java.util.Base64
import java.util.UUID

/** RAM-only single-peer lease. No provider URI, local pathname or original
 * metadata enters the relay. Each photo can be attached at most once. */
internal class PhoneShareVault(private val now: () -> Long) {
    companion object {
        const val LIFE = 300_000L
        const val COUNT = 6
        const val THUMB = 16_384
        const val PHOTO = 262_144
        fun jpeg(bytes: ByteArray, limit: Int): Boolean {
            if (bytes.size !in 4..limit || bytes[0] != 0xff.toByte() ||
                bytes[1] != 0xd8.toByte() || bytes[bytes.size-2] != 0xff.toByte() ||
                bytes.last() != 0xd9.toByte()) return false
            for (i in 1 until bytes.lastIndex) {
                if (bytes[i] == 0xff.toByte() && bytes[i+1] == 0xe1.toByte()) return false
            }
            return true
        }
    }
    private data class Item(val full: ByteArray, val thumb: ByteArray) {
        fun erase() { full.fill(0); thumb.fill(0) }
    }
    private val items = linkedMapOf<String, Item>()
    private var device = ""
    private var binding = ""
    private var created = 0L
    private var epoch = 0L

    @Synchronized fun replace(id: String, pair: String, photos: List<Pair<ByteArray, ByteArray>>): Long {
        require(id.matches(Regex("[A-Za-z0-9_-]{1,80}")) && pair.matches(Regex("[0-9a-f]{64}")))
        require(photos.size in 1..COUNT && photos.all { jpeg(it.first, PHOTO) && jpeg(it.second, THUMB) })
        clear()
        device = id
        binding = pair
        created = now()
        photos.forEach { (full, thumb) ->
            items[UUID.randomUUID().toString()] = Item(full.copyOf(), thumb.copyOf())
        }
        return epoch
    }
    @Synchronized fun clear(id: String? = null, generation: Long? = null) {
        if ((id != null && device != id) || (generation != null && generation != epoch)) return
        ++epoch
        items.values.forEach { it.erase() }
        items.clear()
        device = ""
        binding = ""
    }
    private fun authorized(id: String, pair: String): Boolean {
        if (now() - created !in 0L until LIFE) clear()
        return id.isNotEmpty() && device == id && binding == pair
    }
    @Synchronized fun recent(id: String, pair: String): List<Map<String,String>> {
        if (!authorized(id,pair)) return emptyList()
        return items.map { (key, value) ->
            mapOf("id" to key, "data" to Base64.getEncoder().encodeToString(value.thumb))
        }
    }
    @Synchronized fun consume(id: String, pair: String, ref: String): Pair<Long,ByteArray> {
        check(authorized(id,pair))
        val item = checkNotNull(items.remove(ref))
        return try { epoch to item.full.copyOf() } finally { item.erase() }
    }
    @Synchronized fun checkLive(id: String, pair: String, generation: Long) {
        check(authorized(id,pair) && epoch == generation)
    }
}
