package com.openmausbot.android

/** A 2xx transport response alone says nothing about command completion. */
internal class MacCommandReceipt private constructor(
    val status: String,
    val exitCode: Int,
    val output: String,
    val stopped: Boolean?,
) {
    val isError: Boolean get() = status != "success"

    companion object {
        fun unknown() = MacCommandReceipt(
            "unknown", -1, "无法确认远程命令的执行结果，请在 Mac 上核实后再决定是否重试。", null,
        )

        fun parse(fields: Map<String, Any?>): MacCommandReceipt {
            val code = fields["exitCode"] as? Int ?: return unknown()
            val output = fields["output"] as? String ?: return unknown()
            val stopped = fields["stopped"] as? Boolean ?: return unknown()
            if (code !in -1..255) return unknown()
            // Additive fields from newer hosts are ignored, but the fields
            // above must always be present and internally consistent. Legacy
            // hosts returned only exitCode/output/stopped, so that fallback
            // applies only when neither status nor isError was sent at all.
            val hasStatus = fields.containsKey("status")
            val hasError = fields.containsKey("isError")
            val status = if (!hasStatus && !hasError) {
                when {
                    code < 0 -> return unknown()
                    stopped -> "stopped" // Legacy hosts did not specify why.
                    code == 0 -> "success"
                    else -> "failed"
                }
            } else {
                val status = fields["status"] as? String ?: return unknown()
                val error = fields["isError"] as? Boolean ?: return unknown()
                if (error != (status != "success")) return unknown()
                when (status) {
                    "success" -> if (code != 0 || stopped) return unknown()
                    "failed" -> if (code == 0 || stopped) return unknown()
                    "timed_out", "cancelled" -> if (!stopped) return unknown()
                    else -> return unknown()
                }
                status
            }
            return MacCommandReceipt(status, code, output, stopped)
        }
    }
}
