package com.maloy.muzza

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import com.maloy.muzza.db.MuzzaDatabase
import kotlinx.datetime.TimeZone
import kotlinx.datetime.toLocalDateTime
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlin.time.Instant

@Serializable
internal data class IosLegacyListeningEvent(
    val item: IosMediaItem,
    val playlistID: String? = null,
    val playedAt: Double,
)

@Serializable
internal data class IosListeningPlay(
    val eventID: String,
    val item: IosMediaItem,
    val playlistID: String? = null,
    val playedAt: Double,
    val playTime: Long = 0L,
)

// Swift Date's encoded value and period cutoffs use the 2001 reference date.
private const val APPLE_REFERENCE_DATE_SECONDS = 978_307_200.0

@Serializable
data class IosRankedListeningItem(val item: IosMediaItem, val count: Long)

@Serializable
data class IosRankedListeningArtist(
    val artist: IosArtistMetadata,
    val count: Long,
    val fallbackThumbnail: String? = null,
)

@Serializable
data class IosListeningStatistics(
    val tracks: List<IosRankedListeningItem> = emptyList(),
    val albums: List<IosRankedListeningItem> = emptyList(),
    val artists: List<IosRankedListeningArtist> = emptyList(),
    val playlists: Map<String, Long> = emptyMap(),
)

internal class IosListeningStore(private val driver: SqlDriver) {
    init {
        listOf(
            """
            CREATE TABLE IF NOT EXISTS iosListeningEvent (
                id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                eventKey TEXT NOT NULL UNIQUE,
                eventId INTEGER UNIQUE,
                legacyPosition INTEGER,
                playedAt REAL NOT NULL,
                songId TEXT NOT NULL,
                albumId TEXT,
                playlistId TEXT,
                item TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS iosListeningArtist (
                listeningId INTEGER NOT NULL,
                position INTEGER NOT NULL,
                artistKey TEXT NOT NULL,
                artist TEXT NOT NULL,
                thumbnail TEXT,
                PRIMARY KEY (listeningId, position)
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS iosListeningMigration (
                name TEXT NOT NULL PRIMARY KEY
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS iosRecentPlayedAt (
                songId TEXT NOT NULL PRIMARY KEY,
                playedAt REAL NOT NULL
            )
            """,
            "CREATE INDEX IF NOT EXISTS iosListeningEvent_time ON iosListeningEvent(playedAt)",
            "CREATE INDEX IF NOT EXISTS iosListeningEvent_song ON iosListeningEvent(songId, playedAt)",
            "CREATE INDEX IF NOT EXISTS iosListeningEvent_album ON iosListeningEvent(albumId, playedAt)",
            "CREATE INDEX IF NOT EXISTS iosListeningEvent_playlist ON iosListeningEvent(playlistId, playedAt)",
            "CREATE INDEX IF NOT EXISTS iosListeningArtist_key ON iosListeningArtist(artistKey, listeningId)",
        ).forEach { driver.execute(null, it.trimIndent(), 0).value }
        backfillLegacyPlayTimes()
    }

    private fun backfillLegacyPlayTimes() {
        val migration = "recommendation-play-time-v1"
        val completed = driver.executeQuery(
            null,
            "SELECT 1 FROM iosListeningMigration WHERE name = ?",
            { cursor -> QueryResult.Value(cursor.next().value) },
            1,
        ) { bindString(0, migration) }.value
        if (completed) return

        // Older iOS events stored no play position, so approximate the 30% completion point.
        driver.execute(
            null,
            """
            UPDATE event
            SET playTime = (
                SELECT song.duration * 300
                FROM song
                WHERE song.id = event.songId AND song.duration > 0
            )
            WHERE playTime = 0 AND EXISTS (
                SELECT 1 FROM song
                WHERE song.id = event.songId AND song.duration > 0
            )
            """.trimIndent(),
            0,
        ).value
        driver.execute(
            null,
            """
            UPDATE song
            SET totalPlayTime = (
                SELECT SUM(event.playTime) FROM event WHERE event.songId = song.id
            )
            WHERE EXISTS (SELECT 1 FROM event WHERE event.songId = song.id)
            """.trimIndent(),
            0,
        ).value
        driver.execute(null, "INSERT INTO iosListeningMigration(name) VALUES (?)", 1) {
            bindString(0, migration)
        }.value
    }

    fun legacyMigrated(): Boolean = driver.executeQuery(
        null,
        "SELECT 1 FROM iosListeningMigration WHERE name = ?",
        { cursor -> QueryResult.Value(cursor.next().value) },
        1,
    ) { bindString(0, LEGACY_MIGRATION) }.value

    fun markLegacyMigrated() {
        driver.execute(null, "INSERT OR IGNORE INTO iosListeningMigration(name) VALUES (?)", 1) {
            bindString(0, LEGACY_MIGRATION)
        }.value
    }

    fun lastInsertedId(): Long = driver.executeQuery(
        null,
        "SELECT last_insert_rowid()",
        { cursor ->
            check(cursor.next().value)
            QueryResult.Value(requireNotNull(cursor.getLong(0)))
        },
        0,
    ).value

    fun hasPlay(play: IosListeningPlay): Boolean = driver.executeQuery(
        null,
        """
        SELECT listening.playedAt, listening.playlistId, listening.item, event.playTime
        FROM iosListeningEvent listening
        JOIN event ON event.id = listening.eventId
        WHERE listening.eventKey = ?
        """.trimIndent(),
        { cursor ->
            if (!cursor.next().value) {
                QueryResult.Value(false)
            } else {
                check(
                    cursor.getDouble(0) == play.playedAt &&
                        cursor.getString(1) == play.playlistID &&
                        iosJson.decodeFromString<IosMediaItem>(requireNotNull(cursor.getString(2))) == play.item &&
                        cursor.getLong(3) == play.playTime,
                ) { "A listening event identifier was reused for a different play." }
                QueryResult.Value(true)
            }
        },
        1,
    ) { bindString(0, "play:${play.eventID}") }.value

    fun insertLegacy(position: Int, event: IosLegacyListeningEvent) {
        require(event.playedAt.isFinite()) { "Invalid previous listening timestamp." }
        insert(
            key = "legacy:$position",
            eventId = null,
            legacyPosition = position.toLong(),
            playedAt = event.playedAt,
            playlistId = event.playlistID,
            item = event.item,
        )
    }

    fun insertPlay(play: IosListeningPlay, eventId: Long) {
        insert(
            key = "play:${play.eventID}",
            eventId = eventId,
            legacyPosition = null,
            playedAt = play.playedAt,
            playlistId = play.playlistID,
            item = play.item,
        )
        setRecentPlayedAt(play.item.id, play.playedAt + APPLE_REFERENCE_DATE_SECONDS)
    }

    private fun insert(
        key: String,
        eventId: Long?,
        legacyPosition: Long?,
        playedAt: Double,
        playlistId: String?,
        item: IosMediaItem,
    ) {
        require(playedAt.isFinite()) { "Invalid listening timestamp." }
        driver.execute(
            null,
            """
            INSERT INTO iosListeningEvent(
                eventKey, eventId, legacyPosition, playedAt, songId, albumId, playlistId, item
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """.trimIndent(),
            8,
        ) {
            bindString(0, key)
            bindLong(1, eventId)
            bindLong(2, legacyPosition)
            bindDouble(3, playedAt)
            bindString(4, item.id)
            bindString(5, item.album?.id)
            bindString(6, playlistId)
            bindString(7, iosJson.encodeToString(item))
        }.value
        val listeningId = lastInsertedId()
        item.artists.forEachIndexed { index, artist ->
            driver.execute(
                null,
                """
                INSERT INTO iosListeningArtist(listeningId, position, artistKey, artist, thumbnail)
                VALUES (?, ?, ?, ?, ?)
                """.trimIndent(),
                5,
            ) {
                bindLong(0, listeningId)
                bindLong(1, index.toLong())
                bindString(2, artist.id ?: artist.name)
                bindString(3, iosJson.encodeToString(artist))
                bindString(4, artist.thumbnail)
            }.value
        }
    }

    fun setRecentPlayedAt(songId: String, playedAt: Double) {
        require(playedAt.isFinite()) { "Invalid recent listening timestamp." }
        driver.execute(
            null,
            """
            INSERT INTO iosRecentPlayedAt(songId, playedAt) VALUES (?, ?)
            ON CONFLICT(songId) DO UPDATE SET playedAt = excluded.playedAt
            """.trimIndent(),
            2,
        ) {
            bindString(0, songId)
            bindDouble(1, playedAt)
        }.value
    }

    fun replaceRecentPlayedAt(timestamps: Map<String, Double>) {
        driver.execute(null, "DELETE FROM iosRecentPlayedAt", 0).value
        timestamps.forEach { (songId, playedAt) -> setRecentPlayedAt(songId, playedAt) }
    }

    fun importRecentPlayedAt(timestamps: Map<String, Double>) {
        timestamps.forEach { (songId, playedAt) ->
            require(playedAt.isFinite()) { "Invalid recent listening timestamp." }
            driver.execute(
                null,
                "INSERT OR IGNORE INTO iosRecentPlayedAt(songId, playedAt) VALUES (?, ?)",
                2,
            ) {
                bindString(0, songId)
                bindDouble(1, playedAt)
            }.value
        }
    }

    fun recentPlayedAt(): Map<String, Double> = driver.executeQuery(
        null,
        "SELECT songId, playedAt FROM iosRecentPlayedAt",
        { cursor ->
            val timestamps = mutableMapOf<String, Double>()
            while (cursor.next().value) {
                timestamps[requireNotNull(cursor.getString(0))] = requireNotNull(cursor.getDouble(1))
            }
            QueryResult.Value(timestamps)
        },
        0,
    ).value

    fun topRemoteSongIds(limit: Long): List<String> = driver.executeQuery(
        null,
        """
        SELECT event.songId FROM event
        JOIN song ON song.id = event.songId
        WHERE song.isLocal = 0
        GROUP BY event.songId
        ORDER BY COUNT(*) DESC, MAX(event.timestamp) DESC
        LIMIT ?
        """.trimIndent(),
        { cursor ->
            val ids = mutableListOf<String>()
            while (cursor.next().value) ids += requireNotNull(cursor.getString(0))
            QueryResult.Value(ids)
        },
        1,
    ) { bindLong(0, limit) }.value

    fun mostPlayedSongIds(fromTimeStamp: String, limit: Long): List<String> = driver.executeQuery(
        null,
        """
        SELECT event.songId
        FROM event
        JOIN song ON song.id = event.songId
        WHERE event.timestamp > ?
        GROUP BY event.songId
        ORDER BY SUM(event.playTime) DESC
        LIMIT ?
        """.trimIndent(),
        { cursor ->
            val ids = mutableListOf<String>()
            while (cursor.next().value) ids += requireNotNull(cursor.getString(0))
            QueryResult.Value(ids)
        },
        2,
    ) {
        bindString(0, fromTimeStamp)
        bindLong(1, limit)
    }.value

    fun mostPlayedArtistIds(fromTimeStamp: String, limit: Long): List<String> = driver.executeQuery(
        null,
        """
        SELECT artist.id
        FROM artist
        JOIN (
            SELECT songArtistMap.artistId, SUM(played.songTotalPlayTime) AS totalPlayTime
            FROM songArtistMap
            JOIN (
                SELECT songId, SUM(playTime) AS songTotalPlayTime
                FROM event
                WHERE timestamp > ?
                GROUP BY songId
            ) AS played ON songArtistMap.songId = played.songId
            GROUP BY songArtistMap.artistId
            ORDER BY totalPlayTime DESC
            LIMIT ?
        ) AS mostPlayed ON artist.id = mostPlayed.artistId
        """.trimIndent(),
        { cursor ->
            val ids = mutableListOf<String>()
            while (cursor.next().value) ids += requireNotNull(cursor.getString(0))
            QueryResult.Value(ids)
        },
        2,
    ) {
        bindString(0, fromTimeStamp)
        bindLong(1, limit)
    }.value

    fun statistics(cutoff: Double?): IosListeningStatistics {
        require(cutoff == null || cutoff.isFinite()) { "Invalid statistics period." }
        return IosListeningStatistics(
            tracks = rankedItems("songId", cutoff),
            albums = rankedItems("albumId", cutoff),
            artists = rankedArtists(cutoff),
            playlists = playlistCounts(cutoff),
        )
    }

    private fun rankedItems(column: String, cutoff: Double?): List<IosRankedListeningItem> {
        check(column == "songId" || column == "albumId")
        val period = if (cutoff == null) "" else "AND e.playedAt >= ?"
        val sql = """
            WITH filtered AS (
                SELECT e.$column AS itemKey, e.item,
                    COUNT(*) OVER (PARTITION BY e.$column) AS plays,
                    ROW_NUMBER() OVER (
                        PARTITION BY e.$column
                        ORDER BY (e.legacyPosition IS NULL), e.legacyPosition, e.id
                    ) AS firstPosition
                FROM iosListeningEvent e
                WHERE e.$column IS NOT NULL AND e.$column <> '' $period
            ),
            ranked AS (SELECT * FROM filtered WHERE firstPosition = 1),
            threshold AS (SELECT plays FROM ranked ORDER BY plays DESC LIMIT 1 OFFSET 4)
            SELECT item, plays FROM ranked
            WHERE plays >= COALESCE((SELECT plays FROM threshold), 0)
        """.trimIndent()
        return driver.executeQuery(
            null,
            sql,
            { cursor ->
                val items = mutableListOf<IosRankedListeningItem>()
                while (cursor.next().value) {
                    items += IosRankedListeningItem(
                        item = iosJson.decodeFromString(requireNotNull(cursor.getString(0))),
                        count = requireNotNull(cursor.getLong(1)),
                    )
                }
                QueryResult.Value(items)
            },
            if (cutoff == null) 0 else 1,
        ) { if (cutoff != null) bindDouble(0, cutoff) }.value
    }

    private fun rankedArtists(cutoff: Double?): List<IosRankedListeningArtist> {
        val period = if (cutoff == null) "" else "AND e.playedAt >= ?"
        val sql = """
            WITH filtered AS (
                SELECT a.artistKey, a.artist, a.thumbnail, a.position, e.id, e.legacyPosition,
                    COUNT(*) OVER (PARTITION BY a.artistKey) AS plays,
                    ROW_NUMBER() OVER (
                        PARTITION BY a.artistKey
                        ORDER BY (e.legacyPosition IS NULL), e.legacyPosition, e.id, a.position
                    ) AS firstPosition,
                    FIRST_VALUE(a.thumbnail) OVER (
                        PARTITION BY a.artistKey
                        ORDER BY (a.thumbnail IS NULL OR a.thumbnail = ''),
                            (e.legacyPosition IS NULL), e.legacyPosition, e.id, a.position
                    ) AS fallbackThumbnail
                FROM iosListeningArtist a
                JOIN iosListeningEvent e ON e.id = a.listeningId
                WHERE a.artistKey <> '' $period
            ),
            ranked AS (SELECT * FROM filtered WHERE firstPosition = 1),
            threshold AS (SELECT plays FROM ranked ORDER BY plays DESC LIMIT 1 OFFSET 4)
            SELECT ranked.artist, ranked.plays, ranked.fallbackThumbnail FROM ranked
            WHERE ranked.plays >= COALESCE((SELECT plays FROM threshold), 0)
        """.trimIndent()
        return driver.executeQuery(
            null,
            sql,
            { cursor ->
                val artists = mutableListOf<IosRankedListeningArtist>()
                while (cursor.next().value) {
                    artists += IosRankedListeningArtist(
                        artist = iosJson.decodeFromString(requireNotNull(cursor.getString(0))),
                        count = requireNotNull(cursor.getLong(1)),
                        fallbackThumbnail = cursor.getString(2),
                    )
                }
                QueryResult.Value(artists)
            },
            if (cutoff == null) 0 else 1,
        ) { if (cutoff != null) bindDouble(0, cutoff) }.value
    }

    private fun playlistCounts(cutoff: Double?): Map<String, Long> {
        val period = if (cutoff == null) "" else "AND playedAt >= ?"
        return driver.executeQuery(
            null,
            """
            SELECT playlistId, COUNT(*) FROM iosListeningEvent
            WHERE playlistId IS NOT NULL $period GROUP BY playlistId
            """.trimIndent(),
            { cursor ->
                val counts = mutableMapOf<String, Long>()
                while (cursor.next().value) {
                    counts[requireNotNull(cursor.getString(0))] = requireNotNull(cursor.getLong(1))
                }
                QueryResult.Value(counts)
            },
            if (cutoff == null) 0 else 1,
        ) { if (cutoff != null) bindDouble(0, cutoff) }.value
    }

    fun clear() {
        driver.execute(null, "DELETE FROM iosListeningArtist", 0).value
        driver.execute(null, "DELETE FROM iosListeningEvent", 0).value
        driver.execute(null, "DELETE FROM iosRecentPlayedAt", 0).value
        markLegacyMigrated()
    }

    private companion object {
        const val LEGACY_MIGRATION = "play-events-and-recent-v1"
    }
}

internal fun iosListeningTimestamp(playedAt: Double): String =
    Instant.fromEpochMilliseconds(((playedAt + APPLE_REFERENCE_DATE_SECONDS) * 1_000).toLong())
        .toLocalDateTime(TimeZone.currentSystemDefault()).toString()

internal fun MuzzaDatabase.migrateIosListeningHistory(
    store: IosListeningStore,
    eventsJson: String,
    recentJson: String,
) {
    transaction {
        if (store.legacyMigrated()) return@transaction
        val events = iosJson.decodeFromString<List<IosLegacyListeningEvent>>(eventsJson)
        val recent = iosJson.decodeFromString<Map<String, Double>>(recentJson)
        // The old statistics and shared history have no common event identifier.
        events.forEachIndexed { position, event ->
            val item = if (event.item.title.isBlank()) event.item.copy(title = event.item.id) else event.item
            store.insertLegacy(position, event.copy(item = item))
            saveSong(item)
            val playTime = (item.duration ?: 0).coerceAtLeast(0) * 300L
            eventQueries.insert(item.id, iosListeningTimestamp(event.playedAt), playTime)
            songQueries.updateTotalPlayTime(playTime, item.id)
        }
        store.importRecentPlayedAt(recent)
        store.markLegacyMigrated()
    }
}

internal fun MuzzaDatabase.recordIosListeningPlay(store: IosListeningStore, play: IosListeningPlay) {
    require(play.eventID.isNotBlank() && play.playedAt.isFinite() && play.playTime >= 0) {
        "Invalid listening event."
    }
    transaction {
        if (store.hasPlay(play)) return@transaction
        val timestamp = iosListeningTimestamp(play.playedAt)
        val historyItem = if (play.item.title.isBlank()) play.item.copy(title = play.item.id) else play.item
        saveSong(historyItem)
        eventQueries.insert(play.item.id, timestamp, play.playTime)
        songQueries.updateTotalPlayTime(play.playTime, play.item.id)
        store.insertPlay(play, store.lastInsertedId())
    }
}

internal fun MuzzaDatabase.clearIosListeningHistory(store: IosListeningStore) {
    transaction {
        eventQueries.clearAll()
        store.clear()
    }
}
