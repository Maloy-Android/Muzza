package com.maloy.soundsearch

data class RecognizedSong(
    val title: String,
    val artist: String?,
    val album: String?,
    val artworkUrl: String?,
    /** YouTube video id of the track, when Google links one. */
    val youtubeVideoId: String?,
    /** Google knowledge-graph "mid". */
    val googleId: String?,
    /** Where in the submitted audio the match was found, in milliseconds. */
    val clipOffsetMs: Long?,
    /** Where in the song the submitted audio starts, in milliseconds. */
    val songOffsetMs: Long?,
    /** Melody match probability, 0 to 1. Null for exact recording matches. */
    val score: Float? = null,
)

sealed class RecognitionResult {
    /** Candidates, best first. Humming can return several. */
    data class Match(val songs: List<RecognizedSong>) : RecognitionResult()
    data object NoMatch : RecognitionResult()
    data class Failure(val message: String, val cause: Throwable? = null) : RecognitionResult()
}
