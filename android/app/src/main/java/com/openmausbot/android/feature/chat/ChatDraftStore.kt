package com.openmausbot.android.feature.chat

import android.content.Context

/**
 * The composer draft, keyed by conversation.
 *
 * FlClash keeps a page's state alive while another page sits on top of it; a
 * separate activity cannot do that, so the draft is the one piece of
 * conversation state that has to outlive the window. Leaving a conversation
 * (top-bar back, system gesture, Home) and coming back restores what was
 * typed, opening another thread of the same bot swaps drafts instead of
 * carrying one over, and sending clears the stored text.
 *
 * The key is `ownerId|threadId`, so a bot's "new conversation" draft and each
 * of its threads keep their own text.
 */
internal object ChatDraftStore {

    private const val PREFS = "omb_chat_drafts"

    fun key(ownerId: String?, threadId: String?): String =
        "${ownerId.orEmpty()}|${threadId.orEmpty()}"

    fun load(context: Context, ownerId: String?, threadId: String?): String =
        prefs(context).getString(key(ownerId, threadId), "").orEmpty()

    fun save(context: Context, ownerId: String?, threadId: String?, text: String) {
        val editor = prefs(context).edit()
        if (text.isBlank()) {
            editor.remove(key(ownerId, threadId))
        } else {
            editor.putString(key(ownerId, threadId), text)
        }
        editor.apply()
    }

    fun clear(context: Context, ownerId: String?, threadId: String?) {
        prefs(context).edit().remove(key(ownerId, threadId)).apply()
    }

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
