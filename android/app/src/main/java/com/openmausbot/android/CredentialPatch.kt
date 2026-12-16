package com.openmausbot.android

import org.json.JSONObject

/**
 * The same `credential name -> PUT /api/config patch` table the desktop's
 * `credential:set` handler uses (electron/credential-patch.mjs). Android has
 * no Electron main process to inject keys into the server's child environment,
 * so the key is written to the server's own encrypted store instead.
 */
object CredentialPatch {
    fun patch(name: String, value: String, options: JSONObject?): JSONObject? {
        val out = JSONObject()
        fun set(section: String, field: String = "key") {
            out.put(section, JSONObject().put(field, value))
        }
        when (name) {
            "openaiApiKey" -> set("openai")
            "anthropicApiKey" -> {
                val anthropic = JSONObject().put("key", value)
                if (options?.optBoolean("everyClaudeBot", true) == false) anthropic.put("everyClaudeBot", false)
                out.put("anthropic", anthropic)
            }
            "openrouterApiKey" -> set("openrouter")
            "mistralApiKey" -> set("mistral")
            "cerebrasApiKey" -> set("cerebras")
            "groqApiKey" -> set("groq")
            "greenferenceApiKey" -> set("greenference")
            "modelgoApiKey" -> set("modelgo")
            "metaApiKey" -> set("meta")
            "deepseekApiKey" -> set("deepseek")
            "openaiCompatApiKey" -> set("openaiCompat")
            "composioApiKey" -> set("composio", "apiKey")
            "xaiApiKey" -> set("xai")
            "boxToken" -> set("box", "token")
            "opencodeGoApiKey" -> set("opencodeGo", "apiKey")
            "ttsKey" -> set("tts")
            "fishAudioKey" -> set("tts", "fishKey")
            "geminiTtsKey" -> set("tts", "geminiKey")
            "jevApiKey" -> set("decider")
            "openrouterDeciderKey" -> set("decider", "openrouterKey")
            "workersAiToken" -> set("decider", "workersAiToken")
            "customDeciderKey" -> set("decider", "customKey")
            "openaiImageApiKey" -> set("imageGen")
            "customImageApiKey" -> set("imageGen", "customApiKey")
            "geminiImageApiKey" -> set("imageGen", "geminiKey")
            "openaiLiveKey" -> set("live")
            "tregApiKey" -> set("treg")
            "postizApiKey" -> set("postiz")
            else -> return null
        }
        return out
    }
}
