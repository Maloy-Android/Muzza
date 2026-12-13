package com.maloy.soundsearch

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File

/**
 * Recognizes a real recording against the live service. Needs ffmpeg and network access;
 * runs only when SOUNDSEARCH_LIVE_AUDIO names an audio file of a released song.
 *
 * The audio is encoded to Opus by ffmpeg, split into packets and re-muxed with
 * [OggOpusWriter], the same path the app uses for microphone audio.
 */
class LiveRecognitionTest {
    private val audio = System.getenv("SOUNDSEARCH_LIVE_AUDIO").orEmpty()

    @Test
    fun recognizesSong() = runBlocking {
        assumeTrue("SOUNDSEARCH_LIVE_AUDIO not set", audio.isNotEmpty())
        val source = File.createTempFile("soundsearch", ".ogg")
        val remuxed = File.createTempFile("soundsearch-remux", ".ogg")
        try {
            ffmpeg("-ss", System.getenv("SOUNDSEARCH_LIVE_START") ?: "45", "-t", "20", "-i", audio, "-vn", "-ac", "1", "-ar", "16000",
                "-c:a", "libopus", "-b:a", "36k", "-frame_duration", "20", source.path)
            val packets = OggPackets.read(source.readBytes()).drop(2) // OpusHead, OpusTags

            val writer = OggOpusWriter()
            val pages = ArrayList<ByteArray>()
            pages += writer.headerPages()
            var granule = 312L
            for (packet in packets) {
                granule += 960
                writer.writePacket(packet, granule).takeIf { it.isNotEmpty() }?.let(pages::add)
            }
            pages += writer.finish()
            remuxed.writeBytes(pages.fold(ByteArray(0)) { acc, p -> acc + p })
            // ffmpeg rejects pages with a bad CRC or lacing.
            ffmpeg("-v", "error", "-xerror", "-i", remuxed.path, "-f", "null", "-")

            val result = SoundSearch.recognize(flow {
                for (page in pages) {
                    emit(page)
                    delay(200) // pages hold 200 ms of audio: stream at real time
                }
            })
            println("Live result: $result")
            assertTrue(result is RecognitionResult.Match)
            val expectedTitle = System.getenv("SOUNDSEARCH_LIVE_TITLE")
            if (!expectedTitle.isNullOrEmpty()) {
                assertEquals(expectedTitle.lowercase(), (result as RecognitionResult.Match).songs.first().title.lowercase())
            }
        } finally {
            source.delete()
            remuxed.delete()
        }
    }

    private fun ffmpeg(vararg args: String) {
        val process = ProcessBuilder(listOf("ffmpeg", "-hide_banner", "-y") + args)
            .redirectErrorStream(true).start()
        val output = process.inputStream.bufferedReader().readText()
        check(process.waitFor() == 0) { "ffmpeg failed: $output" }
    }
}

/** Test-only Ogg demuxer: returns the packets of a single logical stream. */
private object OggPackets {
    fun read(data: ByteArray): List<ByteArray> {
        val packets = ArrayList<ByteArray>()
        var current = java.io.ByteArrayOutputStream()
        var i = 0
        while (i < data.size) {
            check(String(data, i, 4) == "OggS") { "bad capture pattern at $i" }
            val segments = data[i + 26].toInt() and 0xFF
            var body = i + 27 + segments
            for (s in 0 until segments) {
                val len = data[i + 27 + s].toInt() and 0xFF
                current.write(data, body, len)
                body += len
                if (len < 255) {
                    packets += current.toByteArray()
                    current = java.io.ByteArrayOutputStream()
                }
            }
            i = body
        }
        return packets
    }
}
