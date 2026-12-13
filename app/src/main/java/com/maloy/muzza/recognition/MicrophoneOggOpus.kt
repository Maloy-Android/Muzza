package com.maloy.muzza.recognition

import android.Manifest
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaFormat
import android.media.MediaRecorder
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.annotation.RequiresPermission
import com.maloy.soundsearch.OggOpusWriter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn

private const val SAMPLE_RATE = 16_000
private const val BIT_RATE = 36_000
private const val PRE_SKIP = 312
private const val TIMEOUT_US = 10_000L

/** Song recognition needs the platform Opus encoder, added in Android 10. */
val isSongRecognitionSupported: Boolean
    get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

/**
 * Records the microphone as a live Ogg/Opus stream (16 kHz mono), the format the sound search
 * service expects. Each emission is one or more complete Ogg pages. The flow completes after
 * [maxDurationMs] of audio, or stops recording as soon as the collector is cancelled.
 */
@RequiresApi(Build.VERSION_CODES.Q)
@RequiresPermission(Manifest.permission.RECORD_AUDIO)
fun microphoneOggOpus(
    maxDurationMs: Long = 20_000,
    /** Receives the input loudness, 0 to 1, about ten times a second. */
    onLevel: (Float) -> Unit = {},
): Flow<ByteArray> = flow {
    val minBuffer = AudioRecord.getMinBufferSize(
        SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
    )
    val record = AudioRecord(
        MediaRecorder.AudioSource.MIC, SAMPLE_RATE,
        AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
        maxOf(minBuffer, SAMPLE_RATE), // at least 0.5 s of 16-bit audio
    )
    val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
    try {
        check(record.state == AudioRecord.STATE_INITIALIZED) { "Microphone unavailable" }
        codec.configure(
            MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, SAMPLE_RATE, 1).apply {
                setInteger(MediaFormat.KEY_BIT_RATE, BIT_RATE)
            },
            null, null, MediaCodec.CONFIGURE_FLAG_ENCODE,
        )
        codec.start()
        record.startRecording()

        val writer = OggOpusWriter(channels = 1, inputSampleRate = SAMPLE_RATE, preSkip = PRE_SKIP)
        emit(writer.headerPages())

        val maxSamples = SAMPLE_RATE * maxDurationMs / 1000
        var samplesQueued = 0L
        var inputDone = false
        val info = MediaCodec.BufferInfo()
        var previousPtsUs = -1L
        while (true) {
            currentCoroutineContext().ensureActive()
            if (!inputDone) {
                val index = codec.dequeueInputBuffer(TIMEOUT_US)
                if (index >= 0) {
                    val buffer = codec.getInputBuffer(index)!!
                    buffer.clear()
                    val ptsUs = samplesQueued * 1_000_000 / SAMPLE_RATE
                    if (samplesQueued >= maxSamples) {
                        codec.queueInputBuffer(index, 0, 0, ptsUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        // Read at most 100 ms per buffer so cancellation is noticed quickly.
                        val read = record.read(buffer, minOf(buffer.capacity(), SAMPLE_RATE / 10 * 2))
                        check(read >= 0) { "Microphone read failed: $read" }
                        onLevel(buffer.rmsLevel(read))
                        codec.queueInputBuffer(index, 0, read, ptsUs, 0)
                        samplesQueued += read / 2
                    }
                }
            }
            val out = codec.dequeueOutputBuffer(info, TIMEOUT_US)
            if (out < 0) continue
            val isConfig = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
            if (!isConfig && info.size > 0) {
                val packet = ByteArray(info.size)
                codec.getOutputBuffer(out)!!.apply {
                    position(info.offset)
                    get(packet)
                }
                // Granule positions count 48 kHz samples at the end of each packet.
                val frameUs = if (previousPtsUs >= 0) info.presentationTimeUs - previousPtsUs else 20_000L
                previousPtsUs = info.presentationTimeUs
                val granule = PRE_SKIP + (info.presentationTimeUs + frameUs.coerceIn(2_500, 60_000)) * 48 / 1000
                writer.writePacket(packet, granule).takeIf { it.isNotEmpty() }?.let { emit(it) }
            }
            codec.releaseOutputBuffer(out, false)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                emit(writer.finish())
                break
            }
        }
    } finally {
        runCatching { record.stop() }
        record.release()
        runCatching { codec.stop() }
        codec.release()
    }
}.flowOn(Dispatchers.IO)

/** RMS of [bytes] bytes of 16-bit PCM, mapped from -50..0 dBFS to 0..1. */
private fun java.nio.ByteBuffer.rmsLevel(bytes: Int): Float {
    val samples = duplicate().apply { position(0); limit(bytes) }
        .order(java.nio.ByteOrder.LITTLE_ENDIAN).asShortBuffer()
    if (!samples.hasRemaining()) return 0f
    var sum = 0.0
    val count = samples.remaining()
    while (samples.hasRemaining()) {
        val s = samples.get() / 32768.0
        sum += s * s
    }
    val db = 10 * kotlin.math.log10(sum / count + 1e-10)
    return ((db + 50) / 50).toFloat().coerceIn(0f, 1f)
}
