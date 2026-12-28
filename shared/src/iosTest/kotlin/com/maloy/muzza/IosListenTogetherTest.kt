package com.maloy.muzza

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class IosListenTogetherTest {
    private val gzipPayload = byteArrayOf(
        31, -117, 8, 0, 0, 0, 0, 0, 2, 3, 43, -82, -52, 75, 86, 40, 44, 77, 45,
        77, 85, 40, 72, -84, -52, -55, 79, 76, 1, 0, 50, -44, -71, 28, 18, 0, 0, 0,
    )

    @Test
    fun decodesCompressedEnvelope() {
        val envelope = PbWriter().also {
            it.string(1, "sync_playback")
            it.bytes(2, gzipPayload)
            it.bool(3, true)
        }.toByteArray()
        val (type, payload) = decodeListenTogetherEnvelope(envelope)
        assertEquals("sync_playback", type)
        assertContentEquals("sync queue payload".encodeToByteArray(), payload)
    }

    @Test
    fun leavesUncompressedEnvelopeUnchanged() {
        val payload = "queue".encodeToByteArray()
        val envelope = PbWriter().also {
            it.string(1, "sync_state")
            it.bytes(2, payload)
        }.toByteArray()
        val (type, decoded) = decodeListenTogetherEnvelope(envelope)
        assertEquals("sync_state", type)
        assertContentEquals(payload, decoded)
    }

    @Test
    fun rejectsTruncatedCompressedPayload() {
        assertFailsWith<IllegalArgumentException> {
            decodeListenTogetherGzip(gzipPayload.copyOf(gzipPayload.size - 5))
        }
    }

    @Test
    fun rejectsTrailingDataAfterCompressedPayload() {
        assertFailsWith<IllegalArgumentException> {
            decodeListenTogetherGzip(gzipPayload + byteArrayOf(1, 2, 3))
        }
    }

    @Test
    fun decodesConcatenatedGzipMembers() {
        assertContentEquals(
            "sync queue payloadsync queue payload".encodeToByteArray(),
            decodeListenTogetherGzip(gzipPayload + gzipPayload),
        )
    }

    @Test
    fun ignoresStaleRevisionsButAcceptsCurrentAndLegacyEvents() {
        assertEquals(true, isListenTogetherRevisionStale(4, 5))
        assertEquals(false, isListenTogetherRevisionStale(5, 5))
        assertEquals(false, isListenTogetherRevisionStale(0, 5))
    }
}
