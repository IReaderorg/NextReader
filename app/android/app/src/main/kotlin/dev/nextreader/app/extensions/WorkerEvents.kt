package dev.nextreader.app.extensions

import android.util.JsonReader
import android.util.JsonToken
import org.json.JSONObject
import java.io.StringReader

/** Treat IPC from a compromised interpreter as hostile, even with the isolated UID. */
internal object WorkerEvents {
    fun fetchOrTerminal(data: ByteArray): WorkerFetch? {
        val text = data.decodeToString(throwOnInvalidSequence = true)
        val json = JsonReader(StringReader(text))
        var version = 0
        var type = ""
        var serial = 0
        var maxBytes = 0
        var remainingMs = 0
        var url = ""
        var method = ""
        var headers = emptyMap<String, String>()
        var body: String? = null

        val fields = json.fields { field ->
            when (field) {
                "v" -> version = json.number()
                "type" -> type = json.string()
                "serial" -> serial = json.number()
                "maxBytes" -> maxBytes = json.number()
                "remainingMs" -> remainingMs = json.number()
                "request" -> {
                    require(data.size <= 128 shl 10)
                    val request = json.fields { key ->
                        when (key) {
                            "url" -> url = json.string()
                            "method" -> method = json.string()
                            "headers" -> {
                                val values = mutableMapOf<String, String>()
                                json.fields { name ->
                                    require(values.size < 4)
                                    values[name] = json.string()
                                }
                                headers = values
                            }
                            "body" -> if (json.peek() == JsonToken.NULL) json.nextNull() else body = json.string()
                            else -> throw IllegalArgumentException()
                        }
                    }
                    require(request == setOf("url", "method", "headers", "body"))
                }
                "output", "error" -> json.skipValue()
                else -> throw IllegalArgumentException()
            }
        }
        require(version == 1 && json.peek() == JsonToken.END_DOCUMENT)
        when (type) {
            "fetch" -> {
                require(fields == setOf("v", "type", "serial", "request", "remainingMs", "maxBytes"))
                return WorkerFetch(serial, url, method, headers, body, remainingMs, maxBytes)
            }
            "error" -> require(fields == setOf("v", "type", "error"))
            "result" -> require(fields == setOf("v", "type", "output"))
            else -> throw IllegalArgumentException()
        }
        return null
    }

    fun response(request: WorkerFetch, reply: WorkerReply?): ByteArray {
        val event = JSONObject().put("v", 1).put("serial", request.serial)
        if (reply == null) {
            event.put("type", "denied")
        } else {
            event.put("type", "response").put("status", reply.status)
                .put("headers", JSONObject(reply.headers)).put("body", reply.body)
        }
        return event.toString().encodeToByteArray()
    }

    private inline fun JsonReader.fields(block: (String) -> Unit): Set<String> {
        val fields = mutableSetOf<String>()
        beginObject()
        while (hasNext()) {
            val name = nextName()
            require(fields.add(name))
            block(name)
        }
        endObject()
        return fields
    }

    private fun JsonReader.number(): Int {
        require(peek() == JsonToken.NUMBER)
        return nextInt()
    }

    private fun JsonReader.string(): String {
        require(peek() == JsonToken.STRING)
        return nextString()
    }
}
