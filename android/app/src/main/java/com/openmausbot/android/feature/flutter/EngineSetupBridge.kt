package com.openmausbot.android.feature.flutter

import android.content.Context
import android.net.Uri
import com.openmausbot.android.SettingsApi
import com.openmausbot.android.SettingsData
import io.flutter.plugin.common.MethodCall

internal object EngineSetupBridge {
    fun perform(context: Context, call: MethodCall): Map<String, Any?> {
        val id = call.argument<String>("instanceId").orEmpty()
        require(id.isNotBlank())
        val flowId = call.argument<String>("flowId").orEmpty()
        fun flow(value: SettingsData.ProviderAuthFlow) = mapOf(
            "phase" to value.phase, "flowId" to value.flowId, "code" to value.userCode,
            "url" to value.authorizationUrl, "reason" to value.reason, "expiresAt" to value.expiresAt)
        fun saved(value: SettingsApi.Result): Map<String, Any?> {
            check(value.ok) { value.error ?: "Could not save configuration" }
            return mapOf("ok" to true)
        }
        return when(call.argument<String>("action")) {
            "start" -> flow(SettingsData.startProviderAuth(context,id))
            "status" -> flow(SettingsData.providerAuthStatus(context,id,flowId))
            "complete" -> flow(SettingsData.completeProviderAuth(context,id,flowId,call.argument<String>("code").orEmpty()))
            "cancel" -> saved(SettingsData.cancelProviderAuth(context,id,flowId))
            "signOut" -> saved(SettingsData.signOutProvider(context,id))
            "install" -> saved(SettingsApi.call(context, "POST", "/api/instances/${Uri.encode(id)}/install", "{}", timeoutMs = 240_000))
            "probe" -> {
                val cli = call.argument<String>("cli").orEmpty().trim()
                require(cli.isNotEmpty() && !cli.any { it.isISOControl() })
                val result = SettingsData.cliTest(context,cli,call.argument<String>("driver").orEmpty())
                if (result.ok) saved(SettingsData.setProviderCli(context,id,cli))
                mapOf("ok" to result.ok, "message" to result.message)
            }
            else -> error("Unknown provider action")
        }
    }
}
