// Host-JVM driver for MobPushTokenOutcome (priv/native/android/MobNotifyBridge.kt).
// Reads a JSON array of register_push scenarios from the file named by args[0]
// and prints a JSON array of what each delivered, in order:
//
//   {"cached": <string or null>,
//    "fetch": "unconfigured"                      getInstance() throws, as it
//                                                 does without Firebase config
//           | {"successful": bool, "result": <string or null>,
//              "exception": <exception or null>}  the token Task's outcome}
//   exception: {"kind": "io" | "runtime" | "anonymous",
//               "message": <string or null>, "cause": <exception or null>}
//
//   → {"delivered": [{"token": t} | {"error": reason, "hasCause": bool}, ...],
//      "fetched": bool}
//
// Driven by test/mob_fcm_envelope_test.exs.
package io.mob.notify.test.pushtoken

import com.google.android.gms.tasks.OnCompleteListener
import com.google.android.gms.tasks.Task
import io.mob.notify.MobPushTokenOutcome
import java.io.File
import java.io.IOException
import org.json.JSONArray
import org.json.JSONObject

// Completes immediately. Like play-services' Task, reading the result of a
// failed task throws.
private class DoneTask(
    override val isSuccessful: Boolean,
    private val value: String?,
    override val exception: Exception?,
) : Task<String?>() {
    override val result: String?
        get() = if (isSuccessful) value else throw IllegalStateException("result of a failed Task")

    override fun addOnCompleteListener(listener: OnCompleteListener<String?>): Task<String?> {
        listener.onComplete(this)
        return this
    }
}

fun main(args: Array<String>) {
    val cases = JSONArray(File(args[0]).readText())
    val out = JSONArray()
    for (i in 0 until cases.length()) {
        val case = cases.getJSONObject(i)
        val delivered = JSONArray()
        var fetched = false
        @Suppress("UNCHECKED_CAST")
        MobPushTokenOutcome.resolve(
            if (case.isNull("cached")) null else case.getString("cached"),
            {
                fetched = true
                when (val fetch = case.get("fetch")) {
                    "unconfigured" -> throw IllegalStateException("Default FirebaseApp is not initialized")
                    is JSONObject -> DoneTask(
                        fetch.getBoolean("successful"),
                        if (fetch.isNull("result")) null else fetch.getString("result"),
                        exception(fetch.opt("exception")),
                    ) as Task<String>
                    else -> error("unknown fetch $fetch")
                }
            },
        ) { outcome ->
            delivered.put(
                when (outcome) {
                    is MobPushTokenOutcome.Token -> JSONObject().put("token", outcome.token)
                    is MobPushTokenOutcome.Error ->
                        JSONObject().put("error", outcome.reason).put("hasCause", outcome.cause != null)
                }
            )
        }
        out.put(JSONObject().put("delivered", delivered).put("fetched", fetched))
    }
    println(out.toString())
}

private fun exception(spec: Any?): Exception? {
    if (spec !is JSONObject) return null
    val message = if (spec.isNull("message")) null else spec.getString("message")
    val cause = exception(spec.opt("cause"))
    return when (val kind = spec.getString("kind")) {
        "io" -> IOException(message, cause)
        "runtime" -> RuntimeException(message, cause)
        "anonymous" -> object : Exception(message, cause) {}
        else -> error("unknown exception kind $kind")
    }
}
