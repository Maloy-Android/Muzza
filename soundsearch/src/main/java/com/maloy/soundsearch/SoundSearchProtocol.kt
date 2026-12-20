package com.maloy.soundsearch

/**
 * Request and response messages of the Google app's sound search
 * ("Play / Sing / Hum") S3 gRPC stream. The wire format is documented in
 * https://github.com/autowert66/gle-soundsearch/blob/main/PROTOCOL.md
 */
internal object SoundSearchProtocol {
    private const val F_REQUEST_TYPE = 1
    private const val F_REQUEST_VERSION = 2
    private const val F_END_OF_AUDIO = 3
    private const val F_LOCALE = 293000
    private const val F_AUDIO_FORMAT = 293100
    private const val F_AUDIO_CHUNK = 293101
    const val F_SPEECH = 35351945

    /** First message of the stream: session type, locale and Ogg/Opus 16 kHz mono audio format. */
    fun header(language: String, country: String): ByteArray = ProtoWriter()
        .string(F_REQUEST_TYPE, "sound-search")
        .int(F_REQUEST_VERSION, 1)
        .message(F_LOCALE) {
            message(3) {
                string(1, language)
                int(2, 2)
            }
        }
        .message(F_AUDIO_FORMAT) {
            float(2, 16000f) // sample rate
            int(3, 10) // codec
            int(4, 1) // channels
        }
        .message(F_SPEECH) {
            message(1) {
                int(2, 0)
                string(4, language)
                string(7, country)
                int(13, 3)
            }
            message(2) {
                int(1, 1) // audio source: microphone
                int(2, 9) // codec
            }
            int(3, 0)
            string(10, "")
        }
        .toByteArray()

    fun audio(chunk: ByteArray): ByteArray = ProtoWriter().message(F_AUDIO_CHUNK) { bytes(1, chunk) }.toByteArray()

    fun endOfAudio(): ByteArray = ProtoWriter().int(F_END_OF_AUDIO, 1).toByteArray()

    fun parse(raw: ByteArray): SoundSearchResponse {
        val top = decodeProto(raw)
        top.bytes(6)?.let { detail ->
            val fields = detail.fields()
            return SoundSearchResponse.Error(
                code = top.varint(2)?.toInt(),
                message = fields.bytes(4)?.string() ?: "error",
            )
        }
        top.bytes(F_SPEECH)?.fields()?.bytes(1)?.fields()?.let { result ->
            val songs = result.filter { it.number == 1 && it.value is ProtoValue.Bytes }
                .mapNotNull { parseSong((it.value as ProtoValue.Bytes).fields()) }
            if (songs.isNotEmpty()) return SoundSearchResponse.Match(songs)
            if (result.varint(2) == 1L) return SoundSearchResponse.NoMatch
        }
        if (top.varint(1) == 1L) return SoundSearchResponse.Done
        return SoundSearchResponse.Status
    }

    private fun parseSong(fields: List<ProtoField>): RecognizedSong? {
        val meta = fields.bytes(3)?.fields() ?: return null
        fun text(n: Int) = meta.bytes(n)?.string()?.takeIf { it.isNotBlank() }
        val clip = fields.bytes(7)?.fields()
        val position = fields.bytes(8)?.fields()
        return RecognizedSong(
            title = text(2) ?: return null,
            artist = text(1),
            album = text(3),
            artworkUrl = text(9),
            youtubeVideoId = text(22),
            googleId = text(21),
            clipOffsetMs = clip?.varint(1),
            songOffsetMs = position?.varint(1),
            score = (fields.firstOrNull { it.number == 1 }?.value as? ProtoValue.Fixed32)?.let { f ->
                val bits = (0 until 4).fold(0) { acc, i -> acc or ((f.value[i].toInt() and 0xFF) shl (8 * i)) }
                // Melody (sing/hum) candidates carry a probability; exact fingerprint
                // matches carry -1, which is not a percentage.
                Float.fromBits(bits).takeIf { it.isFinite() && it in 0f..1f }
            },
        )
    }
}

internal sealed class SoundSearchResponse {
    data class Match(val songs: List<RecognizedSong>) : SoundSearchResponse()
    data object NoMatch : SoundSearchResponse()
    data object Done : SoundSearchResponse()
    data object Status : SoundSearchResponse()
    data class Error(val code: Int?, val message: String) : SoundSearchResponse()
}
