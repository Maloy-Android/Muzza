package com.maloy.muzza

import com.maloy.kugou.KuGou
import com.maloy.lrclib.LrcLib
import com.maloy.muzza.db.Lyrics
import com.maloy.muzza.db.MuzzaDatabase
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.decodeFromString
import kotlin.math.abs

internal fun MuzzaDatabase.cachedIosLyrics(id: String): String? {
    val lyrics = lyricsQueries.selectById(id).executeAsOneOrNull()
    return lyrics?.lyrics?.takeIf(String::isNotBlank) ?: lyrics?.syncedLyrics?.takeIf(String::isNotBlank)
}

internal fun MuzzaDatabase.saveIosManualLyrics(id: String, text: String, replaceExisting: Boolean) {
    require(id.isNotBlank()) { "Invalid song identifier." }
    val existing = lyricsQueries.selectById(id).executeAsOneOrNull()
    if (!replaceExisting && !existing?.lyrics.isNullOrBlank()) return
    val manual = text.trim().takeIf(String::isNotEmpty)
    if (manual == null && existing?.syncedLyrics.isNullOrBlank()) {
        lyricsQueries.delete(id)
    } else {
        lyricsQueries.upsert(Lyrics(id, lyrics = manual, syncedLyrics = existing?.syncedLyrics))
    }
}

fun setIosManualLyrics(
    id: String,
    text: String,
    replaceExisting: Boolean,
    completion: (String) -> Unit,
) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        db.transaction { db.saveIosManualLyrics(id, text, replaceExisting) }
        IosBridgeResponse()
    }
}

fun fetchIosLyrics(json: String, durationSeconds: Int, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val item = iosJson.decodeFromString<IosMediaItem>(json)
    require(item.kind == "song" && item.id.isNotBlank()) { "Invalid song data." }
    val cached = withIosDatabase { db -> db.cachedIosLyrics(item.id) }
    if (!cached.isNullOrBlank()) {
        return@iosLocalRequest IosBridgeResponse(lyrics = cached)
    }

    val artist = item.subtitle.takeIf { it.isNotBlank() && it != "Song" }
        ?: throw IllegalStateException("The artist is required to find lyrics.")
    val duration = durationSeconds.takeIf { it > 0 } ?: item.duration ?: -1
    val lrcResult = LrcLib.lyrics(artist, item.title)
    lrcResult.exceptionOrNull()?.let { if (it is CancellationException) throw it }
    val tracks = lrcResult.getOrNull().orEmpty()
    val candidate = if (duration > 0) {
        tracks.minByOrNull { abs(it.duration - duration) }?.takeIf { abs(it.duration - duration) <= 5 }
    } else {
        tracks.firstOrNull()
    }
    val matchedLyrics = candidate?.syncedLyrics?.takeIf(String::isNotBlank)
    val kugouResult = if (matchedLyrics == null) {
        KuGou.getLyrics(item.title, artist, duration)
    } else {
        null
    }
    kugouResult?.exceptionOrNull()?.let { if (it is CancellationException) throw it }
    val lyrics = (matchedLyrics ?: kugouResult?.getOrNull())?.trim()
        ?.takeIf(String::isNotEmpty)
        ?: throw IllegalStateException(
            listOfNotNull(
                lrcResult.exceptionOrNull()?.message,
                kugouResult?.exceptionOrNull()?.message,
            ).joinToString("; ").ifBlank { "No synchronized lyrics were found." },
        )
    withIosDatabase { db ->
        val existing = db.lyricsQueries.selectById(item.id).executeAsOneOrNull()
        db.lyricsQueries.upsert(Lyrics(item.id, lyrics = existing?.lyrics, syncedLyrics = lyrics))
    }
    IosBridgeResponse(lyrics = lyrics)
}
