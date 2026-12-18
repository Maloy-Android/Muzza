package com.maloy.soundsearch

import org.junit.Assert.assertEquals
import org.junit.Test

class SoundSearchProtocolTest {
    @Test
    fun headerMatchesCapturedRequest() {
        // The minimal en-US session header recovered from the Google app (PROTOCOL.md).
        val expected = "0a0c736f756e642d7365617263681001c2888f010b1a090a05656e2d55531002e28e8f01091500007a46180a2001cad8ed86011b0a0f10002205656e2d55533a025553680312040801100918005200"
        val header = SoundSearchProtocol.header("en-US", "US")
        assertEquals(79, header.size)
        assertEquals(expected, header.hex())
    }

    @Test
    fun parsesMatch() {
        val song = ProtoWriter()
            .message(3) {
                string(1, "Artist")
                string(2, "Title")
                string(3, "Album")
                string(22, "abc123")
            }
            .message(8) { int(1, 42_000) }
            .toByteArray()
        val raw = ProtoWriter().message(SoundSearchProtocol.F_SPEECH) { message(1) { bytes(1, song) } }.toByteArray()
        val parsed = SoundSearchProtocol.parse(raw) as SoundSearchResponse.Match
        val first = parsed.songs.single()
        assertEquals("Title", first.title)
        assertEquals("Artist", first.artist)
        assertEquals("abc123", first.youtubeVideoId)
        assertEquals(42_000L, first.songOffsetMs)
    }

    @Test
    fun parsesNoMatchAndError() {
        val noMatch = ProtoWriter().message(SoundSearchProtocol.F_SPEECH) { message(1) { int(2, 1) } }.toByteArray()
        assertEquals(SoundSearchResponse.NoMatch, SoundSearchProtocol.parse(noMatch))
        val error = ProtoWriter().int(1, 2).int(2, 13).int(5, 1)
            .message(6) { int(1, 13); string(4, "generic") }.toByteArray()
        assertEquals(SoundSearchResponse.Error(13, "generic"), SoundSearchProtocol.parse(error))
    }

    @Test
    fun oggCrcMatchesReference() {
        // CRC of "OggS" with the Ogg polynomial (0x04C11DB7, no reflection, init 0),
        // computed with a bitwise reference implementation.
        assertEquals(0x5FB0A94F.toInt(), OggOpusWriter.oggCrc("OggS".toByteArray()))
    }

    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
}
