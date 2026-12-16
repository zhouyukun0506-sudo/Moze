package com.openmausbot.android

/** Pure wire fixtures. No session, process, pairing or network access. */
fun main() {
    val legacy = mapOf("exitCode" to 0, "output" to "", "stopped" to false)
    val success = legacy + mapOf("status" to "success", "isError" to false)
    val failure = legacy + mapOf("status" to "failed", "exitCode" to -1, "isError" to true)
    val timeout = failure + mapOf("status" to "timed_out", "exitCode" to 15, "stopped" to true)
    val cases = listOf(
        legacy to "success", success to "success",
        legacy + ("exitCode" to 127) to "failed",
        legacy + ("stopped" to true) to "stopped",
        failure to "failed", failure + ("exitCode" to 1) to "failed",
        timeout to "timed_out", timeout + ("status" to "cancelled") to "cancelled",
        timeout + ("exitCode" to 0) to "timed_out",
        // Additive host fields are ignored for both current and legacy shapes.
        (legacy + ("durationMs" to 12) + ("cwd" to "/tmp")) to "success",
        (legacy + ("exitCode" to 127) + ("signal" to "TERM")) to "failed",
        (legacy + ("stopped" to true) + ("durationMs" to 5)) to "stopped",
        (success + ("error" to "failed")) to "success",
        (success + ("durationMs" to 1200) + ("host" to "mac")) to "success",
        (failure + ("durationMs" to 50) + ("host" to "mac")) to "failed",
        (timeout + ("durationMs" to 90_000) + ("error" to "timeout")) to "timed_out",
        (timeout + ("status" to "cancelled") + ("durationMs" to 10)) to "cancelled",
    )
    for ((fields, expected) in cases) {
        val result = MacCommandReceipt.parse(fields)
        check(result.status == expected && result.isError == (expected != "success"))
        check(result.exitCode == fields["exitCode"] && result.stopped == fields["stopped"])
    }
    val malformed: List<Map<String, Any?>> = listOf(
        emptyMap(), mapOf("isError" to true, "output" to "could not create command log"),
        legacy - "exitCode", legacy - "output", legacy - "stopped", success - "isError",
        success - "status", success + ("exitCode" to 1), success + ("stopped" to true),
        success + ("isError" to true), failure + ("exitCode" to 0), timeout + ("stopped" to false),
        success + ("status" to "unrecognized"), success + ("status" to null),
        legacy + ("status" to "success"), legacy + ("isError" to false),
        legacy + ("status" to null), legacy + ("isError" to null),
        success + ("output" to null), success + ("output" to false), success + ("isError" to "false"),
        legacy + ("exitCode" to 0.0), legacy + ("exitCode" to "0"), legacy + ("exitCode" to false),
        legacy + ("exitCode" to 4294967296L), legacy + ("exitCode" to 256), legacy + ("exitCode" to -1),
        legacy + ("stopped" to "false"), legacy + ("stopped" to 0), legacy + ("isError" to true),
        // Additive fields never relax any consistency or range check.
        success + ("durationMs" to 10) + ("exitCode" to 1),
        timeout + ("durationMs" to 10) + ("stopped" to false),
        failure + ("durationMs" to 10) + ("isError" to false),
        legacy + ("extra" to true) + ("exitCode" to -1),
        success + ("error" to "failed") + ("isError" to true),
    )
    for (fields in malformed) {
        val receipt = MacCommandReceipt.parse(fields)
        check(receipt.isError && receipt.status == "unknown" && receipt.exitCode != 0 && receipt.stopped == null)
    }
    println("Mac command receipts: " + cases.size + " valid and " + malformed.size + " malformed fixtures passed")
}
