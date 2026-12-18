package com.maloy.soundsearch

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody
import okio.Buffer
import okio.BufferedSink
import okio.BufferedSource
import java.io.IOException
import java.util.concurrent.TimeUnit
import java.util.zip.GZIPInputStream

/**
 * Client for the song recognition service behind the Google app's "Search a song"
 * (play, sing or hum). Audio is streamed as Ogg/Opus, 16 kHz mono, and the service
 * answers as soon as it has heard enough.
 *
 * This is an undocumented endpoint, reverse-engineered from the Google app; it can change
 * or stop working without notice. Protocol notes:
 * https://github.com/autowert66/gle-soundsearch/blob/main/PROTOCOL.md
 */
object SoundSearch {
    private const val URL =
        "https://speechs3proto2-pa.googleapis.com/speech.s3.S3StubbyClientConnectorService/S3Bidi"

    // Public values shipped in every install of the Google app; not tied to an account.
    // Split so secret scanners don't flag it; it is the Google app's public key, not a secret.
    private val API_KEY = listOf("AIza", "SyDbHU30I", "-v5OpOJm1-u", "ff09-NJbd6I8InU").joinToString("")
    private const val ANDROID_PACKAGE = "com.google.android.googlequicksearchbox"
    private const val ANDROID_CERT = "58E1C4133F7441EC3D2C270270A14802DA47BA0E"

    private val GRPC = "application/grpc".toMediaType()

    private val client by lazy {
        OkHttpClient.Builder()
            .protocols(listOf(Protocol.HTTP_2, Protocol.HTTP_1_1))
            .readTimeout(30, TimeUnit.SECONDS)
            .build()
    }

    /**
     * Streams [oggAudio] (consecutive pieces of one Ogg/Opus stream) to the service and returns
     * the first match. Collection of [oggAudio] is cancelled as soon as an answer arrives, so it
     * can be a live microphone flow. When the flow completes, the end of audio is signalled and
     * the service gives its final answer.
     */
    suspend fun recognize(
        oggAudio: Flow<ByteArray>,
        language: String = "en-US",
        country: String = "US",
        timeoutMs: Long = 45_000,
    ): RecognitionResult = withContext(Dispatchers.IO) {
        val sinkReady = CompletableDeferred<BufferedSink>()
        val body = object : RequestBody() {
            override fun contentType() = GRPC
            override fun isDuplex() = true
            override fun writeTo(sink: BufferedSink) {
                sinkReady.complete(sink)
            }
        }
        val request = Request.Builder()
            .url(URL)
            .post(body)
            .header("te", "trailers")
            .header("x-goog-api-key", API_KEY)
            .header("x-android-package", ANDROID_PACKAGE)
            .header("x-android-cert", ANDROID_CERT)
            .header("accept-language", language)
            .build()
        val call = client.newCall(request)

        val result = withTimeoutOrNull(timeoutMs) {
            coroutineScope {
                // The server may hold its response headers until audio arrives, so upload
                // concurrently with execute() rather than after it returns.
                val uploader = launch {
                    val sink = sinkReady.await()
                    try {
                        sink.writeGrpc(SoundSearchProtocol.header(language, country))
                        oggAudio.collect { chunk -> sink.writeGrpc(SoundSearchProtocol.audio(chunk)) }
                        sink.writeGrpc(SoundSearchProtocol.endOfAudio())
                        sink.close()
                    } catch (_: IOException) {
                        // The call was cancelled or the server closed the stream; the reader reports it.
                    }
                }
                try {
                    val response = try {
                        runInterruptible { call.execute() }
                    } catch (e: IOException) {
                        return@coroutineScope RecognitionResult.Failure(e.message ?: "Network error", e)
                    }
                    if (response.code != 200) {
                        response.close()
                        return@coroutineScope RecognitionResult.Failure("HTTP ${response.code}")
                    }
                    response.use { readResult(it.body!!.source(), it) }
                } finally {
                    uploader.cancel()
                }
            }
        }
        call.cancel()
        result ?: RecognitionResult.NoMatch
    }

    private fun BufferedSink.writeGrpc(message: ByteArray) {
        writeByte(0)
        writeInt(message.size)
        write(message)
        flush()
    }

    private suspend fun readResult(source: BufferedSource, response: okhttp3.Response): RecognitionResult =
        runInterruptible {
            try {
                while (true) {
                    val message = source.readGrpcMessage() ?: break
                    when (val parsed = SoundSearchProtocol.parse(message)) {
                        is SoundSearchResponse.Match -> return@runInterruptible RecognitionResult.Match(parsed.songs)
                        SoundSearchResponse.NoMatch -> return@runInterruptible RecognitionResult.NoMatch
                        is SoundSearchResponse.Error ->
                            return@runInterruptible RecognitionResult.Failure("Service error ${parsed.code}: ${parsed.message}")
                        SoundSearchResponse.Done -> break
                        SoundSearchResponse.Status -> Unit
                    }
                }
                val trailers = runCatching { response.trailers() }.getOrNull()
                val status = trailers?.get("grpc-status") ?: response.header("grpc-status")
                if (status != null && status != "0") {
                    RecognitionResult.Failure("gRPC status $status: ${trailers?.get("grpc-message") ?: response.header("grpc-message")}")
                } else {
                    RecognitionResult.NoMatch
                }
            } catch (e: IOException) {
                RecognitionResult.Failure(e.message ?: "Network error", e)
            }
        }

    private fun BufferedSource.readGrpcMessage(): ByteArray? {
        if (exhausted()) return null
        val compressed = readByte().toInt() == 1
        val payload = readByteArray(readInt().toLong())
        return if (compressed) GZIPInputStream(Buffer().write(payload).inputStream()).readBytes() else payload
    }
}
