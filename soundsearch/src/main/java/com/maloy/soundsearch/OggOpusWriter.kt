package com.maloy.soundsearch

import java.io.ByteArrayOutputStream

/**
 * Packs raw Opus packets into an Ogg stream (RFC 7845), the container the sound search
 * service expects. Packets are buffered and emitted as pages by [writePacket] and [finish].
 */
class OggOpusWriter(
    private val channels: Int = 1,
    private val inputSampleRate: Int = 16000,
    private val preSkip: Int = 312,
    private val serial: Int = (System.nanoTime() and 0x7FFFFFFF).toInt(),
    /** Pages are emitted once they hold this many packets (each usually 20 ms). */
    private val packetsPerPage: Int = 10,
) {
    private var sequence = 0
    private val pending = ArrayList<ByteArray>()
    private var pendingGranule = 0L

    /** The OpusHead and OpusTags pages that must start the stream. */
    fun headerPages(): ByteArray {
        val head = ByteArrayOutputStream().apply {
            write("OpusHead".toByteArray())
            write(1) // version
            write(channels)
            writeLe(preSkip.toLong(), 2)
            writeLe(inputSampleRate.toLong(), 4)
            writeLe(0, 2) // output gain
            write(0) // channel mapping family
        }.toByteArray()
        val vendor = "Muzza".toByteArray()
        val tags = ByteArrayOutputStream().apply {
            write("OpusTags".toByteArray())
            writeLe(vendor.size.toLong(), 4)
            write(vendor)
            writeLe(0, 4) // no user comments
        }.toByteArray()
        return page(listOf(head), granule = 0, flags = FLAG_BOS) + page(listOf(tags), granule = 0, flags = 0)
    }

    /**
     * Adds one Opus packet. [granulePosition] is the 48 kHz sample count at the end of this
     * packet, pre-skip included. Returns a finished page, or an empty array while buffering.
     */
    fun writePacket(packet: ByteArray, granulePosition: Long): ByteArray {
        val segments = pending.sumOf { it.size / 255 + 1 } + packet.size / 255 + 1
        val out = if (segments > 255 && pending.isNotEmpty()) flush(0) else EMPTY
        pending += packet
        pendingGranule = granulePosition
        return if (pending.size >= packetsPerPage) out + flush(0) else out
    }

    /** Emits the remaining packets as the last page of the stream. */
    fun finish(): ByteArray = if (pending.isEmpty()) page(emptyList(), pendingGranule, FLAG_EOS) else flush(FLAG_EOS)

    private fun flush(flags: Int): ByteArray = page(pending.toList(), pendingGranule, flags).also { pending.clear() }

    private fun page(packets: List<ByteArray>, granule: Long, flags: Int): ByteArray {
        val lacing = ByteArrayOutputStream()
        for (packet in packets) {
            repeat(packet.size / 255) { lacing.write(255) }
            lacing.write(packet.size % 255)
        }
        val segmentTable = lacing.toByteArray()
        require(segmentTable.size <= 255) { "page too large" }
        val page = ByteArrayOutputStream().apply {
            write("OggS".toByteArray())
            write(0) // version
            write(flags)
            writeLe(granule, 8)
            writeLe(serial.toLong(), 4)
            writeLe(sequence++.toLong(), 4)
            writeLe(0, 4) // CRC, filled in below
            write(segmentTable.size)
            write(segmentTable)
            packets.forEach { write(it) }
        }.toByteArray()
        val crc = oggCrc(page)
        for (i in 0 until 4) page[22 + i] = (crc ushr (8 * i)).toByte()
        return page
    }

    private fun ByteArrayOutputStream.writeLe(value: Long, bytes: Int) {
        for (i in 0 until bytes) write(((value ushr (8 * i)) and 0xFF).toInt())
    }

    companion object {
        private const val FLAG_BOS = 0x02
        private const val FLAG_EOS = 0x04
        private val EMPTY = ByteArray(0)

        private val CRC_TABLE = IntArray(256) { n ->
            var r = n shl 24
            repeat(8) { r = if (r and 0x80000000.toInt() != 0) (r shl 1) xor 0x04C11DB7 else r shl 1 }
            r
        }

        internal fun oggCrc(data: ByteArray): Int {
            var crc = 0
            for (b in data) crc = (crc shl 8) xor CRC_TABLE[((crc ushr 24) xor (b.toInt() and 0xFF)) and 0xFF]
            return crc
        }
    }
}
