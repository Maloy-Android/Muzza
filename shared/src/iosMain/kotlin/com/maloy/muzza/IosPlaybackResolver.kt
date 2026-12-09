package com.maloy.muzza

import com.maloy.innertube.YouTube
import com.metrolist.innertubex.cipher.PlayerConfigRepository
import com.metrolist.innertubex.cipher.RemotePlayerConfigStore
import com.metrolist.innertubex.cipher.YouTubeCipherService
import com.metrolist.innertubex.extraction.AudioQuality
import com.metrolist.innertubex.extraction.ContentHints
import com.metrolist.innertubex.extraction.InnerTubeExtractor
import com.metrolist.innertubex.extraction.YtConfigParserImpl

private val iosExtractor by lazy {
    val transport = YouTube.extractionTransport()
    val store = RemotePlayerConfigStore(transport.httpClient, PlayerConfigRepository.disabled())
    val cipher = YouTubeCipherService(transport.httpClient, store)
    InnerTubeExtractor(
        configParser = YtConfigParserImpl(transport.httpClient, transport.innerTube, store, cipherService = cipher),
        cipherService = cipher,
        innerTube = transport.innerTube,
    )
}

fun fetchIosPlayerUrl(videoId: String, isExplicit: Boolean, quality: String?, completion: (String) -> Unit) =
    iosRequest(completion) {
        require(videoId.isNotBlank()) { "Missing song identifier." }
        // "standard"/"auto" keep the MP4 (AAC) default: AVPlayer cannot rely on WebM/Opus
        // returned for HIGH/AUTO, so a non-MP4 result falls back to the best MP4 stream.
        val requested = when (quality?.lowercase()) {
            "high" -> AudioQuality.HIGH
            "low" -> AudioQuality.LOW
            else -> AudioQuality.MP4
        }
        suspend fun extract(quality: AudioQuality) = iosExtractor.extract(
            videoId = videoId,
            hints = ContentHints(isExplicit = isExplicit).withStreamCapabilities(
                allowHls = false,
                allowSabr = false,
                allowBoundedRange = false,
            ),
            audioQuality = quality,
        )
        var extracted = extract(requested)
        if (extracted != null && requested != AudioQuality.MP4 &&
            extracted.mimeType?.lowercase()?.contains("mp4") != true
        ) {
            extracted = extract(AudioQuality.MP4) ?: extracted
        }
        val stream = extracted ?: throw IllegalStateException("YouTube did not return a playable audio stream.")
        check(!stream.requireBoundedRange) { "This audio stream requires an unsupported transport." }
        IosBridgeResponse(
            audioUrl = stream.audioUrl,
            headers = stream.headers,
            contentLength = stream.contentLengthBytes,
            loudnessDb = stream.loudnessDb?.toDouble(),
            perceptualLoudnessDb = stream.perceptualLoudnessDb?.toDouble(),
        )
    }
