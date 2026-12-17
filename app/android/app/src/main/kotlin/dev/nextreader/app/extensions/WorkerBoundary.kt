package dev.nextreader.app.extensions

import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.URI
import java.util.concurrent.atomic.AtomicReference

/** A socket transports the bytes. Large plugin and content payloads never enter Binder. */
internal class Frames(input: InputStream, output: OutputStream) {
    private val reader = DataInputStream(input)
    private val writer = DataOutputStream(output)
    private var inbound = 8 shl 20
    private var outbound = 20 shl 20

    fun read(): ByteArray {
        val size = reader.readInt()
        require(size in 1..MAX_FRAME && size + 4 <= inbound)
        inbound -= size + 4
        return ByteArray(size).also { reader.readFully(it) }
    }

    fun write(data: ByteArray) {
        require(data.size in 1..MAX_FRAME && data.size + 4 <= outbound)
        outbound -= data.size + 4
        writer.writeInt(data.size)
        writer.write(data)
        writer.flush()
    }

    companion object {
        const val MAX_FRAME = 4 shl 20
    }
}

/** A service instance can be claimed once, including on pre-29 Android. */
internal class WorkerOwner {
    private val owner = AtomicReference<Pair<Int, Long>?>(null)

    fun acquire(appUid: Int, workerUid: Int, token: Long): Boolean =
        appUid != workerUid && token != 0L && owner.compareAndSet(null, appUid to token)

    fun owns(uid: Int, token: Long): Boolean = owner.get() == uid to token
}

data class WorkerFetch(
    val serial: Int,
    val url: String,
    val method: String,
    val headers: Map<String, String>,
    val body: String?,
    val remainingMs: Int,
    val maxBytes: Int,
)

data class WorkerReply(val status: Int, val headers: Map<String, String>, val body: String)

/** Revalidate the child against grants supplied by the app, independently of JS. */
internal class BrokerBudget(origins: Set<String>) {
    private val approved = origins.toSet()
    private var pendingBytes = 0
    private var nextSerial = 1
    var transferred = 0
        private set

    init {
        require(approved.size <= 32)
        require(approved.all { origin(it) == it })
    }

    fun authorize(request: WorkerFetch) {
        require(pendingBytes == 0 && request.serial == nextSerial && nextSerial <= 12)
        require(request.remainingMs in 1..12000)
        require(request.maxBytes in 1..minOf(2 shl 20, (8 shl 20) - transferred))
        require(origin(request.url) in approved)
        require(request.method == "POST" || request.method == "GET" && request.body == null)
        require((request.body?.encodeToByteArray()?.size ?: 0) <= 64 shl 10)
        validate(request.headers, setOf("accept", "accept-language", "content-type", "x-requested-with"))
        pendingBytes = request.maxBytes
        nextSerial++
    }

    fun accept(reply: WorkerReply) {
        require(pendingBytes > 0 && reply.status in 200..599 && reply.status !in 300..399)
        validate(reply.headers, setOf("content-type", "content-language", "retry-after"))
        require(reply.body.length <= pendingBytes)
        val length = reply.body.encodeToByteArray().size
        require(length <= pendingBytes)
        transferred += length
        pendingBytes = 0
    }

    private fun validate(headers: Map<String, String>, allowed: Set<String>) {
        require(headers.size <= allowed.size)
        var remaining = 16 shl 10
        headers.forEach { (name, value) ->
            require(name in allowed && value.length <= remaining && value.none { it.isISOControl() })
            remaining -= name.length + value.encodeToByteArray().size
            require(remaining >= 0)
        }
    }

    private fun origin(url: String): String {
        require(url.length <= 4096)
        val uri = runCatching { URI(url) }.getOrNull()
        require(uri != null && uri.scheme == "https" && uri.rawFragment == null)
        val host = requireNotNull(uri.host)
        require(host == uri.rawAuthority && host.length <= 253 && host == host.lowercase())
        require('.' in host && host.last() != '.' && host.substringAfterLast('.').first() in 'a'..'z')
        require(blockedSuffixes.none { host.endsWith(it) })
        return "https://$host"
    }

    private companion object {
        val blockedSuffixes = listOf(".localhost", ".local", ".internal", ".lan", ".home", ".home.arpa", ".onion")
    }
}
