package com.maloy.muzza

import io.ktor.client.HttpClient
import io.ktor.client.engine.darwin.Darwin
import io.ktor.client.plugins.websocket.DefaultClientWebSocketSession
import io.ktor.client.plugins.websocket.WebSockets
import io.ktor.client.plugins.websocket.webSocketSession
import io.ktor.client.request.header
import io.ktor.websocket.Frame
import io.ktor.websocket.close
import io.ktor.websocket.readBytes
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlin.math.max
import kotlin.time.Clock

// Wire-compatible port of Android's Listen Together client (metroproto/listentogether.proto).

private class PbWriter {
    private val buf = ArrayList<Byte>()

    private fun varint(value: Long) {
        var x = value
        while ((x and 0x7FL.inv()) != 0L) {
            buf.add(((x and 0x7F) or 0x80).toByte())
            x = x ushr 7
        }
        buf.add(x.toByte())
    }

    private fun tag(field: Int, wire: Int) = varint(((field shl 3) or wire).toLong())

    fun string(field: Int, value: String?) {
        if (value.isNullOrEmpty()) return
        bytes(field, value.encodeToByteArray())
    }

    fun bytes(field: Int, value: ByteArray?) {
        if (value == null) return
        tag(field, 2)
        varint(value.size.toLong())
        value.forEach { buf.add(it) }
    }

    fun long(field: Int, value: Long) {
        if (value == 0L) return
        tag(field, 0)
        varint(value)
    }

    fun bool(field: Int, value: Boolean) {
        if (!value) return
        tag(field, 0)
        varint(1)
    }

    fun float(field: Int, value: Float) {
        if (value == 0f) return
        tag(field, 5)
        val bits = value.toRawBits()
        for (i in 0 until 4) buf.add(((bits ushr (8 * i)) and 0xFF).toByte())
    }

    fun toByteArray(): ByteArray = buf.toByteArray()
}

private class PbReader(private val data: ByteArray) {
    private var pos = 0
    private val fields = HashMap<Int, MutableList<Any>>()

    init {
        while (pos < data.size) {
            val tag = varint()
            val field = (tag ushr 3).toInt()
            when ((tag and 7).toInt()) {
                0 -> add(field, varint())
                1 -> add(field, fixed(8))
                2 -> {
                    val length = varint().toInt()
                    if (length < 0 || pos + length > data.size) break
                    add(field, data.copyOfRange(pos, pos + length))
                    pos += length
                }
                5 -> add(field, fixed(4))
                else -> break
            }
        }
    }

    private fun add(field: Int, value: Any) {
        fields.getOrPut(field) { ArrayList() }.add(value)
    }

    private fun varint(): Long {
        var result = 0L
        var shift = 0
        while (pos < data.size) {
            val c = data[pos++].toInt()
            result = result or ((c and 0x7F).toLong() shl shift)
            if ((c and 0x80) == 0) break
            shift += 7
        }
        return result
    }

    private fun fixed(size: Int): Long {
        var result = 0L
        for (i in 0 until size) {
            if (pos + i >= data.size) break
            result = result or ((data[pos + i].toLong() and 0xFF) shl (8 * i))
        }
        pos += size
        return result
    }

    fun has(field: Int) = fields.containsKey(field)
    fun string(field: Int): String = (fields[field]?.firstOrNull() as? ByteArray)?.decodeToString().orEmpty()
    fun long(field: Int): Long = (fields[field]?.firstOrNull() as? Long) ?: 0L
    fun bool(field: Int) = long(field) != 0L
    fun float(field: Int) = Float.fromBits(long(field).toInt())
    fun bytes(field: Int): ByteArray? = fields[field]?.firstOrNull() as? ByteArray
    fun repeatedBytes(field: Int): List<ByteArray> = fields[field]?.filterIsInstance<ByteArray>().orEmpty()
    fun repeatedStrings(field: Int): List<String> = repeatedBytes(field).map { it.decodeToString() }
}

@Serializable
data class LtTrack(
    val id: String = "",
    val title: String = "",
    val artist: String = "",
    val album: String = "",
    val duration: Long = 0,
    val thumbnail: String = "",
    val suggestedBy: String = "",
)

@Serializable
data class LtUser(
    val userId: String,
    val username: String,
    val isHost: Boolean = false,
    val isConnected: Boolean = true,
)

@Serializable
data class LtSuggestion(
    val suggestionId: String,
    val fromUserId: String,
    val fromUsername: String,
    val track: LtTrack,
)

@Serializable
data class LtSnapshot(
    val connection: String,
    val role: String,
    val userId: String? = null,
    val roomCode: String? = null,
    val hostId: String? = null,
    val users: List<LtUser> = emptyList(),
    val currentTrack: LtTrack? = null,
    val isPlaying: Boolean = false,
    val position: Long = 0,
    val queue: List<LtTrack> = emptyList(),
    val queueTitle: String? = null,
    val pendingJoins: List<LtUser> = emptyList(),
    val pendingSuggestions: List<LtSuggestion> = emptyList(),
    val bufferingUsers: List<String> = emptyList(),
    val message: String? = null,
    val messageSeq: Int = 0,
    val syncSeq: Int = 0,
    val volume: Float = 1f,
    val kicked: Boolean = false,
)

@Serializable
private data class LtCommand(
    val cmd: String,
    val url: String? = null,
    val username: String? = null,
    val roomCode: String? = null,
    val userId: String? = null,
    val reason: String? = null,
    val action: String? = null,
    val trackId: String? = null,
    val position: Long? = null,
    val track: LtTrack? = null,
    val queue: List<LtTrack>? = null,
    val queueTitle: String? = null,
    val insertNext: Boolean? = null,
    val volume: Float? = null,
    val suggestionId: String? = null,
    val autoApprove: Boolean? = null,
    val autoApproveSuggestions: Boolean? = null,
    val blocked: List<String>? = null,
)

private val ltJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
    explicitNulls = false
}

private object IosListenTogether {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val http by lazy { HttpClient(Darwin) { install(WebSockets) } }

    private var listener: ((String) -> Unit)? = null
    private var session: DefaultClientWebSocketSession? = null
    private var readJob: Job? = null
    private var pingJob: Job? = null

    private var serverUrl = ""
    private var connection = "disconnected"
    private var role = "none"
    private var userId: String? = null
    private var roomCode: String? = null
    private var hostId: String? = null
    private var sessionToken: String? = null
    private var username: String? = null
    private var users = listOf<LtUser>()
    private var currentTrack: LtTrack? = null
    private var isPlaying = false
    private var position = 0L
    private var lastUpdate = 0L
    private var volume = 1f
    private var queue = listOf<LtTrack>()
    private var queueTitle: String? = null
    private var pendingJoins = listOf<LtUser>()
    private var pendingSuggestions = listOf<LtSuggestion>()
    private var bufferingUsers = listOf<String>()
    private var message: String? = null
    private var messageSeq = 0
    private var syncSeq = 0
    private var kicked = false
    private var lastRevision = 0L
    private var pending: (() -> Unit)? = null
    private var attempts = 0
    private var intentionalClose = false
    private var autoApprove = false
    private var autoApproveSuggestions = false
    private var blocked = setOf<String>()

    private var offsetMs: Double? = null
    private var bestRoundTrip = Long.MAX_VALUE
    private var pingSequence = 0L

    private fun nowMs() = Clock.System.now().toEpochMilliseconds()

    private fun serverNow(): Long? = offsetMs?.let { (nowMs() + it).toLong() }

    private fun positionAt(base: Long, effectiveAt: Long, playing: Boolean): Long {
        if (!playing || effectiveAt <= 0L) return base
        val server = serverNow() ?: return base
        return base + max(0L, server - effectiveAt)
    }

    fun setListener(value: ((String) -> Unit)?) {
        listener = value
        emit()
    }

    private fun notice(text: String) {
        message = text
        messageSeq++
    }

    private fun emit() {
        val snapshot = LtSnapshot(
            connection = connection,
            role = role,
            userId = userId,
            roomCode = roomCode,
            hostId = hostId,
            users = users,
            currentTrack = currentTrack,
            isPlaying = isPlaying,
            position = positionAt(position, lastUpdate, isPlaying),
            queue = queue,
            queueTitle = queueTitle,
            pendingJoins = pendingJoins,
            pendingSuggestions = pendingSuggestions,
            bufferingUsers = bufferingUsers,
            message = message,
            messageSeq = messageSeq,
            syncSeq = syncSeq,
            volume = volume,
            kicked = kicked,
        )
        listener?.invoke(ltJson.encodeToString(snapshot))
    }

    private fun acceptRevision(revision: Long): Boolean {
        if (revision <= 0L) return true
        if (revision < lastRevision) return false
        lastRevision = revision
        return true
    }

    private fun connect() {
        if (connection == "connecting" || connection == "connected") return
        connection = "connecting"
        offsetMs = null
        bestRoundTrip = Long.MAX_VALUE
        intentionalClose = false
        emit()
        readJob = scope.launch {
            try {
                val s = http.webSocketSession(serverUrl) { header("User-Agent", "Muzza") }
                session = s
                connection = "connected"
                attempts = 0
                emit()
                startPing()
                val token = sessionToken
                if (token != null && roomCode != null) {
                    send("reconnect", PbWriter().also { it.string(1, token) }.toByteArray())
                } else {
                    pending?.invoke()
                    pending = null
                }
                for (frame in s.incoming) {
                    if (frame is Frame.Binary) handle(frame.readBytes())
                }
                onClosed(null)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Throwable) {
                onClosed(error)
            }
        }
    }

    private fun onClosed(error: Throwable?) {
        pingJob?.cancel()
        session = null
        val inRoom = role != "none" && roomCode != null
        connection = if (error != null && !inRoom) "error" else "disconnected"
        if (error != null && !inRoom) notice(error.message ?: "Connection failed")
        emit()
        if (inRoom && !intentionalClose && attempts < 6) {
            attempts++
            scope.launch {
                delay(minOf(30_000L, 1_000L shl attempts))
                if (!intentionalClose && role != "none") connect()
            }
        }
    }

    private fun startPing() {
        pingJob?.cancel()
        pingJob = scope.launch {
            repeat(3) {
                sendPing()
                delay(250)
            }
            while (true) {
                sendPing()
                delay(25_000)
            }
        }
    }

    private fun sendPing() {
        pingSequence++
        send(
            "ping",
            PbWriter().also {
                it.long(1, nowMs())
                it.long(2, pingSequence)
            }.toByteArray(),
        )
    }

    private fun recordPong(clientTime: Long, serverReceive: Long, serverSend: Long) {
        val receivedAt = nowMs()
        if (clientTime <= 0L || clientTime > receivedAt || receivedAt - clientTime > 60_000L) return
        if (serverReceive <= 0L || serverSend < serverReceive) return
        val roundTrip = receivedAt - clientTime
        val network = max(0L, roundTrip - (serverSend - serverReceive))
        val sample = serverSend + network / 2.0 - receivedAt
        if (network < bestRoundTrip) bestRoundTrip = network
        val weight = if (network <= bestRoundTrip + 50L) 0.25 else 0.05
        val previous = offsetMs
        offsetMs = previous?.let { it + weight * (sample - it) } ?: sample
    }

    private fun send(type: String, payload: ByteArray?) {
        val s = session ?: return
        val envelope = PbWriter().also {
            it.string(1, type)
            it.bytes(2, payload ?: ByteArray(0))
        }.toByteArray()
        scope.launch {
            try {
                s.send(Frame.Binary(true, envelope))
            } catch (_: Throwable) {
            }
        }
    }

    private fun trackBytes(track: LtTrack): ByteArray = PbWriter().also {
        it.string(1, track.id)
        it.string(2, track.title)
        it.string(3, track.artist)
        it.string(4, track.album)
        it.long(5, track.duration)
        it.string(6, track.thumbnail)
        it.string(7, track.suggestedBy)
    }.toByteArray()

    private fun parseTrack(data: ByteArray): LtTrack {
        val r = PbReader(data)
        return LtTrack(r.string(1), r.string(2), r.string(3), r.string(4), r.long(5), r.string(6), r.string(7))
    }

    private fun parseUser(data: ByteArray): LtUser {
        val r = PbReader(data)
        return LtUser(r.string(1), r.string(2), r.bool(3), r.bool(4))
    }

    private fun applyRoom(data: ByteArray?) {
        val r = PbReader(data ?: return)
        roomCode = r.string(1).ifEmpty { roomCode }
        hostId = r.string(2)
        users = r.repeatedBytes(3).map(::parseUser)
        currentTrack = r.bytes(4)?.let(::parseTrack)
        isPlaying = r.bool(5)
        position = r.long(6)
        lastUpdate = r.long(7)
        volume = r.float(8).takeIf { it > 0f } ?: 1f
        queue = r.repeatedBytes(9).map(::parseTrack)
        lastRevision = r.long(10)
        syncSeq++
    }

    private fun clearRoom(keepCredentials: Boolean = false) {
        role = "none"
        users = emptyList()
        currentTrack = null
        isPlaying = false
        position = 0
        queue = emptyList()
        queueTitle = null
        pendingJoins = emptyList()
        pendingSuggestions = emptyList()
        bufferingUsers = emptyList()
        hostId = null
        lastRevision = 0
        if (!keepCredentials) {
            sessionToken = null
            roomCode = null
        }
    }

    private fun handle(data: ByteArray) {
        val envelope = PbReader(data)
        val type = envelope.string(1)
        val r = PbReader(envelope.bytes(2) ?: ByteArray(0))
        when (type) {
            "room_created" -> {
                userId = r.string(2)
                roomCode = r.string(1)
                sessionToken = r.string(3)
                hostId = userId
                role = "host"
                lastRevision = 0
                users = listOf(LtUser(userId.orEmpty(), username.orEmpty(), isHost = true))
                currentTrack = null
                queue = emptyList()
                isPlaying = false
                position = 0
                syncSeq++
            }
            "join_request" -> {
                val user = LtUser(r.string(1), r.string(2))
                if (user.username in blocked) {
                    send("reject_join", PbWriter().also { it.string(1, user.userId); it.string(2, "You are blocked") }.toByteArray())
                    return
                }
                if (role == "host" && autoApprove) {
                    send("approve_join", PbWriter().also { it.string(1, user.userId) }.toByteArray())
                } else {
                    pendingJoins = pendingJoins.filter { it.userId != user.userId } + user
                }
            }
            "join_approved" -> {
                userId = r.string(2)
                roomCode = r.string(1)
                sessionToken = r.string(3)
                role = "guest"
                applyRoom(r.bytes(4))
                roomCode = r.string(1)
            }
            "join_rejected" -> {
                notice(r.string(1).ifEmpty { "Join request rejected" })
                clearRoom()
            }
            "user_joined" -> {
                val id = r.string(1)
                users = users.filter { it.userId != id } + LtUser(id, r.string(2))
                pendingJoins = pendingJoins.filter { it.userId != id }
            }
            "user_left" -> users = users.filter { it.userId != r.string(1) }
            "user_disconnected" -> users = users.map { if (it.userId == r.string(1)) it.copy(isConnected = false) else it }
            "user_reconnected" -> users = users.map { if (it.userId == r.string(1)) it.copy(isConnected = true) else it }
            "host_changed" -> {
                val newHost = r.string(1)
                hostId = newHost
                users = users.map { it.copy(isHost = it.userId == newHost) }
                role = if (newHost == userId) "host" else "guest"
            }
            "kicked" -> {
                notice(r.string(1).ifEmpty { "You were removed from the room" })
                kicked = true
                clearRoom()
            }
            "reconnected" -> {
                roomCode = r.string(1)
                userId = r.string(2)
                role = if (r.bool(4)) "host" else "guest"
                applyRoom(r.bytes(3))
                roomCode = r.string(1)
                pending = null
            }
            "sync_playback" -> {
                if (!acceptRevision(r.long(10))) return
                applyPlayback(r)
            }
            "sync_state" -> {
                if (!acceptRevision(r.long(7))) return
                currentTrack = r.bytes(1)?.let(::parseTrack)
                isPlaying = r.bool(2)
                position = r.long(3)
                lastUpdate = r.long(4)
                queue = r.repeatedBytes(5).map(::parseTrack)
                volume = r.float(6).takeIf { it > 0f } ?: volume
                syncSeq++
            }
            "buffer_wait" -> bufferingUsers = r.repeatedStrings(2)
            "buffer_complete" -> bufferingUsers = emptyList()
            "pong" -> recordPong(r.long(1), r.long(2), r.long(3))
            "suggestion_received" -> {
                if (role != "host") return
                val s = LtSuggestion(
                    r.string(1), r.string(2), r.string(3), r.bytes(4)?.let(::parseTrack) ?: LtTrack(),
                )
                if (s.fromUsername in blocked) return
                if (autoApproveSuggestions) {
                    send("approve_suggestion", PbWriter().also { it.string(1, s.suggestionId) }.toByteArray())
                } else {
                    pendingSuggestions = pendingSuggestions + s
                }
            }
            "suggestion_approved", "suggestion_rejected" ->
                pendingSuggestions = pendingSuggestions.filter { it.suggestionId != r.string(1) }
            "error" -> {
                val code = r.string(1)
                notice(r.string(2).ifEmpty { code })
                if (code == "session_not_found") {
                    val code2 = roomCode
                    val name = username
                    val wasGuest = role == "guest"
                    clearRoom()
                    if (wasGuest && code2 != null && name != null) joinRoom(code2, name)
                }
            }
            else -> return
        }
        emit()
    }

    private fun applyPlayback(r: PbReader) {
        val action = r.string(1)
        val trackId = r.string(2)
        val pos = r.long(3)
        val track = r.bytes(4)?.let(::parseTrack)
        val actionQueue = r.repeatedBytes(6).map(::parseTrack)
        val serverTime = r.long(9)
        val revision = r.long(10)
        when (action) {
            "play", "pause", "seek" -> {
                if (action != "seek") isPlaying = action == "play"
                position = pos
                if (serverTime > 0L) lastUpdate = serverTime
                if (trackId.isNotEmpty() && currentTrack?.id != trackId && track != null) currentTrack = track
            }
            "change_track" -> {
                currentTrack = track
                isPlaying = false
                position = 0
                if (serverTime > 0L) lastUpdate = serverTime
                if (revision > 0L) queue = actionQueue
                r.string(7).takeIf { it.isNotEmpty() }?.let { queueTitle = it }
            }
            "queue_add" -> if (track != null) {
                queue = if (revision > 0L) actionQueue else if (r.bool(5)) listOf(track) + queue else queue + track
            }
            "queue_remove" -> if (trackId.isNotEmpty()) {
                queue = if (revision > 0L) actionQueue else queue.filter { it.id != trackId }
            }
            "queue_clear" -> queue = if (revision > 0L) actionQueue else emptyList()
            "sync_queue" -> queue = actionQueue
            "set_volume" -> volume = r.float(8).coerceIn(0f, 1f)
        }
        syncSeq++
    }

    private fun createRoom(name: String) {
        clearRoom()
        lastRevision = 0
        username = name
        kicked = false
        runWhenConnected { send("create_room", PbWriter().also { it.string(1, name) }.toByteArray()) }
    }

    private fun joinRoom(code: String, name: String) {
        clearRoom()
        lastRevision = 0
        username = name
        kicked = false
        runWhenConnected {
            send("join_room", PbWriter().also { it.string(1, code.uppercase()); it.string(2, name) }.toByteArray())
        }
    }

    private fun runWhenConnected(action: () -> Unit) {
        if (connection == "connected") {
            action()
        } else {
            pending = action
            if (connection != "connecting") connect()
        }
    }

    private fun leave() {
        send("leave_room", null)
        intentionalClose = true
        clearRoom()
        pending = null
        val s = session
        session = null
        pingJob?.cancel()
        readJob?.cancel()
        scope.launch { try { s?.close() } catch (_: Throwable) {} }
        connection = "disconnected"
        emit()
    }

    fun command(json: String) {
        val c = try { ltJson.decodeFromString<LtCommand>(json) } catch (_: Throwable) { return }
        when (c.cmd) {
            "config" -> {
                c.autoApprove?.let { autoApprove = it }
                c.autoApproveSuggestions?.let { autoApproveSuggestions = it }
                c.blocked?.let { blocked = it.toSet() }
                return
            }
            "create" -> { c.url?.let { serverUrl = it }; createRoom(c.username.orEmpty()) }
            "join" -> { c.url?.let { serverUrl = it }; joinRoom(c.roomCode.orEmpty(), c.username.orEmpty()) }
            "leave" -> leave()
            "ensureConnected" -> {
                if (role != "none" && roomCode != null && connection != "connected" && connection != "connecting") {
                    attempts = 0
                    connect()
                }
                return
            }
            "approve" -> {
                val id = c.userId ?: return
                pendingJoins = pendingJoins.filter { it.userId != id }
                send("approve_join", PbWriter().also { it.string(1, id) }.toByteArray())
            }
            "reject" -> {
                val id = c.userId ?: return
                pendingJoins = pendingJoins.filter { it.userId != id }
                send("reject_join", PbWriter().also { it.string(1, id); it.string(2, c.reason ?: "Rejected by host") }.toByteArray())
            }
            "kick" -> send("kick_user", PbWriter().also { it.string(1, c.userId); it.string(2, c.reason ?: "Removed by host") }.toByteArray())
            "transfer" -> send("transfer_host", PbWriter().also { it.string(1, c.userId) }.toByteArray())
            "bufferReady" -> send("buffer_ready", PbWriter().also { it.string(1, c.trackId) }.toByteArray())
            "requestSync" -> send("request_sync", null)
            "suggest" -> c.track?.let { t ->
                send("suggest_track", PbWriter().also { it.bytes(1, trackBytes(t)) }.toByteArray())
            }
            "approveSuggestion" -> {
                val id = c.suggestionId ?: return
                pendingSuggestions = pendingSuggestions.filter { it.suggestionId != id }
                send("approve_suggestion", PbWriter().also { it.string(1, id) }.toByteArray())
            }
            "rejectSuggestion" -> {
                val id = c.suggestionId ?: return
                pendingSuggestions = pendingSuggestions.filter { it.suggestionId != id }
                send("reject_suggestion", PbWriter().also { it.string(1, id); it.string(2, c.reason ?: "Rejected by host") }.toByteArray())
            }
            "playback" -> {
                if (role != "host") return
                val action = c.action ?: return
                val captured = serverNow().takeIf {
                    c.position != null && action in setOf("play", "pause", "seek")
                } ?: 0L
                send(
                    "playback_action",
                    PbWriter().also {
                        it.string(1, action)
                        it.string(2, c.trackId)
                        it.long(3, c.position ?: 0L)
                        c.track?.let { t -> it.bytes(4, trackBytes(t)) }
                        it.bool(5, c.insertNext == true)
                        c.queue?.forEach { t -> it.bytes(6, trackBytes(t)) }
                        it.string(7, c.queueTitle)
                        it.float(8, c.volume ?: 0f)
                        it.long(11, captured)
                    }.toByteArray(),
                )
                // The server doesn't echo host actions; keep the local mirror in step.
                when (action) {
                    "play", "pause" -> { isPlaying = action == "play"; position = c.position ?: position; lastUpdate = serverNow() ?: lastUpdate }
                    "seek" -> { position = c.position ?: position; lastUpdate = serverNow() ?: lastUpdate }
                    "change_track" -> { currentTrack = c.track; isPlaying = false; position = 0; c.queue?.let { queue = it }; queueTitle = c.queueTitle }
                    "sync_queue" -> c.queue?.let { queue = it }
                }
            }
            else -> return
        }
        emit()
    }
}

fun setIosListenTogetherListener(listener: ((String) -> Unit)?) = IosListenTogether.setListener(listener)

fun iosListenTogetherCommand(json: String) = IosListenTogether.command(json)
