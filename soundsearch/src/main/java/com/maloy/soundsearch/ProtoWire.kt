package com.maloy.soundsearch

import java.io.ByteArrayOutputStream

/** Minimal protobuf wire-format encoder/decoder; the service has no published schema. */
internal class ProtoWriter {
    private val out = ByteArrayOutputStream()

    fun varint(value: Long) = apply {
        var v = value
        while (true) {
            val b = (v and 0x7F).toInt()
            v = v ushr 7
            if (v == 0L) {
                out.write(b)
                return@apply
            }
            out.write(b or 0x80)
        }
    }

    private fun tag(field: Int, wire: Int) = varint(((field.toLong()) shl 3) or wire.toLong())

    fun int(field: Int, value: Long) = tag(field, 0).varint(value)

    fun bytes(field: Int, data: ByteArray) = apply {
        tag(field, 2).varint(data.size.toLong())
        out.write(data)
    }

    fun string(field: Int, value: String) = bytes(field, value.toByteArray())

    fun message(field: Int, block: ProtoWriter.() -> Unit) = bytes(field, ProtoWriter().apply(block).toByteArray())

    fun float(field: Int, value: Float) = apply {
        tag(field, 5)
        val bits = java.lang.Float.floatToIntBits(value)
        for (i in 0 until 4) out.write((bits ushr (8 * i)) and 0xFF)
    }

    fun toByteArray(): ByteArray = out.toByteArray()
}

internal sealed class ProtoValue {
    data class VarInt(val value: Long) : ProtoValue()
    class Bytes(val value: ByteArray) : ProtoValue() {
        fun string() = value.toString(Charsets.UTF_8)
        fun fields() = decodeProto(value)
    }
    class Fixed32(val value: ByteArray) : ProtoValue()
    class Fixed64(val value: ByteArray) : ProtoValue()
}

internal data class ProtoField(val number: Int, val value: ProtoValue)

internal fun decodeProto(raw: ByteArray): List<ProtoField> {
    val fields = ArrayList<ProtoField>()
    var i = 0
    fun readVarint(): Long {
        var result = 0L
        var shift = 0
        while (true) {
            if (i >= raw.size) throw IllegalArgumentException("truncated varint")
            val b = raw[i++].toInt() and 0xFF
            result = result or ((b and 0x7F).toLong() shl shift)
            if (b and 0x80 == 0) return result
            shift += 7
        }
    }
    fun take(n: Int): ByteArray {
        if (n < 0 || i + n > raw.size) throw IllegalArgumentException("truncated field")
        return raw.copyOfRange(i, i + n).also { i += n }
    }
    while (i < raw.size) {
        val key = readVarint()
        val number = (key ushr 3).toInt()
        val value = when ((key and 7).toInt()) {
            0 -> ProtoValue.VarInt(readVarint())
            1 -> ProtoValue.Fixed64(take(8))
            2 -> ProtoValue.Bytes(take(readVarint().toInt()))
            5 -> ProtoValue.Fixed32(take(4))
            else -> throw IllegalArgumentException("unsupported wire type ${key and 7}")
        }
        fields += ProtoField(number, value)
    }
    return fields
}

internal fun List<ProtoField>.bytes(number: Int) =
    firstOrNull { it.number == number && it.value is ProtoValue.Bytes }?.value as ProtoValue.Bytes?

internal fun List<ProtoField>.varint(number: Int) =
    (firstOrNull { it.number == number && it.value is ProtoValue.VarInt }?.value as ProtoValue.VarInt?)?.value
