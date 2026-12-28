package com.maloy.muzza

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import com.maloy.muzza.data.db.toDb
import com.maloy.muzza.data.db.toModel
import com.maloy.muzza.db.MuzzaDatabase
import com.maloy.muzza.domain.model.AlbumEntity
import com.maloy.muzza.domain.model.ArtistEntity
import com.maloy.muzza.domain.model.PlaylistEntity
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString

@Serializable
internal data class IosCollectionKey(
    val scope: String,
    val locale: String,
    val kind: String,
    val id: String,
    val params: String,
)

internal const val IOS_LOCAL_LIBRARY_SCOPE = "local"

internal class IosCollectionStore(private val driver: SqlDriver) {
    private data class Header(
        val response: IosBridgeResponse,
        val cachedAt: Long,
        val itemCount: Long,
        val sectionCount: Long,
    )

    init {
        driver.execute(
            null,
            "CREATE INDEX IF NOT EXISTS event_songId_timestamp ON event(songId, timestamp DESC, id DESC)",
            0,
        ).value
        driver.execute(
            null,
            """
            CREATE TABLE IF NOT EXISTS iosCollectionCache (
                cacheKey TEXT NOT NULL PRIMARY KEY,
                response TEXT NOT NULL,
                cachedAt INTEGER NOT NULL,
                itemCount INTEGER NOT NULL,
                sectionCount INTEGER NOT NULL
            )
            """.trimIndent(),
            0,
        ).value
        driver.execute(
            null,
            """
            CREATE TABLE IF NOT EXISTS iosLibrarySource (
                scope TEXT NOT NULL,
                category TEXT NOT NULL,
                itemId TEXT NOT NULL,
                PRIMARY KEY (scope, category, itemId)
            )
            """.trimIndent(),
            0,
        ).value
        driver.execute(
            null,
            """
            CREATE TABLE IF NOT EXISTS iosAlbumMetadata (
                albumId TEXT NOT NULL PRIMARY KEY,
                artists TEXT,
                detailsSynced INTEGER NOT NULL DEFAULT 0
            )
            """.trimIndent(),
            0,
        ).value
        driver.execute(
            null,
            """
            CREATE TABLE IF NOT EXISTS iosCollectionItem (
                cacheKey TEXT NOT NULL,
                position INTEGER NOT NULL,
                item TEXT NOT NULL,
                PRIMARY KEY (cacheKey, position)
            )
            """.trimIndent(),
            0,
        ).value
        driver.execute(
            null,
            """
            CREATE TABLE IF NOT EXISTS iosCollectionSection (
                cacheKey TEXT NOT NULL,
                position INTEGER NOT NULL,
                section TEXT NOT NULL,
                PRIMARY KEY (cacheKey, position)
            )
            """.trimIndent(),
            0,
        ).value
        val obsoleteKeys = driver.executeQuery(
            null,
            "SELECT cacheKey FROM iosCollectionCache",
            { cursor ->
                val keys = mutableListOf<String>()
                while (cursor.next().value) {
                    val encoded = requireNotNull(cursor.getString(0))
                    val key = iosJson.decodeFromString<IosCollectionKey>(encoded)
                    if (key.kind !in setOf("album", "playlist")) keys += encoded
                }
                QueryResult.Value(keys)
            },
            0,
        ).value
        for (key in obsoleteKeys) {
            for (table in listOf("iosCollectionItem", "iosCollectionSection", "iosCollectionCache")) {
                driver.execute(null, "DELETE FROM $table WHERE cacheKey = ?", 1) {
                    bindString(0, key)
                }.value
            }
        }
    }

    private fun encodedKey(key: IosCollectionKey): String = iosJson.encodeToString(key)

    private fun header(key: String): Header? = driver.executeQuery(
        null,
        "SELECT response, cachedAt, itemCount, sectionCount FROM iosCollectionCache WHERE cacheKey = ?",
        { cursor ->
            QueryResult.Value(
                if (cursor.next().value) {
                    Header(
                        response = iosJson.decodeFromString<IosBridgeResponse>(requireNotNull(cursor.getString(0))),
                        cachedAt = requireNotNull(cursor.getLong(1)),
                        itemCount = requireNotNull(cursor.getLong(2)),
                        sectionCount = requireNotNull(cursor.getLong(3)),
                    )
                } else {
                    null
                },
            )
        },
        1,
    ) { bindString(0, key) }.value

    fun load(key: IosCollectionKey): IosBridgeResponse? {
        val encoded = encodedKey(key)
        val header = header(encoded) ?: return null
        val items = driver.executeQuery(
            null,
            "SELECT item FROM iosCollectionItem WHERE cacheKey = ? ORDER BY position",
            { cursor ->
                val result = mutableListOf<IosMediaItem>()
                while (cursor.next().value) {
                    result += iosJson.decodeFromString<IosMediaItem>(requireNotNull(cursor.getString(0)))
                }
                QueryResult.Value(result)
            },
            1,
        ) { bindString(0, encoded) }.value
        val sections = driver.executeQuery(
            null,
            "SELECT section FROM iosCollectionSection WHERE cacheKey = ? ORDER BY position",
            { cursor ->
                val result = mutableListOf<IosMediaSection>()
                while (cursor.next().value) {
                    result += iosJson.decodeFromString<IosMediaSection>(requireNotNull(cursor.getString(0)))
                }
                QueryResult.Value(result)
            },
            1,
        ) { bindString(0, encoded) }.value
        return header.response.copy(items = items, sections = sections, cachedAt = header.cachedAt)
    }

    fun hasCompleteItems(key: IosCollectionKey): Boolean {
        val saved = header(encodedKey(key)) ?: return false
        return saved.response.continuation == null
    }

    fun contains(key: IosCollectionKey): Boolean = header(encodedKey(key)) != null

    fun needsCompleteRefresh(key: IosCollectionKey, page: IosBridgeResponse): Boolean {
        val saved = header(encodedKey(key)) ?: return false
        val hasSavedContent = saved.itemCount > 0 ||
            (key.kind == "artistItems" && saved.sectionCount > 0)
        return key.kind in setOf("album", "playlist", "artistItems") &&
            page.continuation != null && hasSavedContent
    }

    // Returns the first inserted item position, or null if this continuation was already consumed.
    fun writePage(
        key: IosCollectionKey,
        page: IosBridgeResponse,
        continuation: String?,
        fetchedAt: Long,
    ): Long? {
        val encoded = encodedKey(key)
        val existing = header(encoded)
        if (continuation == null && existing != null) {
            check(!needsCompleteRefresh(key, page)) {
                "The full collection must be loaded before replacing its saved copy."
            }
            val explicitlyEmptyPlaylist = key.kind == "playlist" &&
                page.collection?.songCountText?.let { Regex("""^\D*0(?:\D|$)""").containsMatchIn(it) } == true
            val unexpectedlyEmpty = when (key.kind) {
                "album", "playlist" -> existing.itemCount > 0 && page.items.isEmpty() && !explicitlyEmptyPlaylist
                "artist" -> existing.sectionCount > 0 && page.sections.isEmpty()
                "artistItems" -> (existing.itemCount > 0 || existing.sectionCount > 0) &&
                    page.items.isEmpty() && page.sections.isEmpty() && page.continuation == null
                else -> false
            }
            check(!unexpectedlyEmpty) { "YouTube returned an empty collection. Try again." }
        }
        val previous = if (continuation == null) null else (existing ?: return null)
        if (previous != null && previous.response.continuation != continuation) return null
        val itemOffset = previous?.itemCount ?: 0L
        val sectionOffset = previous?.sectionCount ?: 0L
        if (previous == null) {
            driver.execute(null, "DELETE FROM iosCollectionItem WHERE cacheKey = ?", 1) {
                bindString(0, encoded)
            }.value
            driver.execute(null, "DELETE FROM iosCollectionSection WHERE cacheKey = ?", 1) {
                bindString(0, encoded)
            }.value
        }
        page.items.forEachIndexed { index, item ->
            driver.execute(
                null,
                "INSERT INTO iosCollectionItem(cacheKey, position, item) VALUES (?, ?, ?)",
                3,
            ) {
                bindString(0, encoded)
                bindLong(1, itemOffset + index)
                bindString(2, iosJson.encodeToString(item))
            }.value
        }
        page.sections.forEachIndexed { index, section ->
            driver.execute(
                null,
                "INSERT INTO iosCollectionSection(cacheKey, position, section) VALUES (?, ?, ?)",
                3,
            ) {
                bindString(0, encoded)
                bindLong(1, sectionOffset + index)
                bindString(2, iosJson.encodeToString(section))
            }.value
        }
        val response = if (previous == null) {
            page
        } else {
            previous.response.copy(
                collection = page.collection ?: previous.response.collection,
                continuation = page.continuation,
                relatedContinuation = page.relatedContinuation ?: previous.response.relatedContinuation,
            )
        }.copy(items = emptyList(), sections = emptyList(), cachedAt = null)
        driver.execute(
            null,
            """
            INSERT OR REPLACE INTO iosCollectionCache(cacheKey, response, cachedAt, itemCount, sectionCount)
            VALUES (?, ?, ?, ?, ?)
            """.trimIndent(),
            5,
        ) {
            bindString(0, encoded)
            bindString(1, iosJson.encodeToString(response))
            bindLong(2, previous?.cachedAt ?: fetchedAt)
            bindLong(3, itemOffset + page.items.size)
            bindLong(4, sectionOffset + page.sections.size)
        }.value
        return itemOffset
    }

    fun writeRelatedPage(key: IosCollectionKey, page: IosBridgeResponse, continuation: String) {
        val encoded = encodedKey(key)
        val previous = header(encoded) ?: return
        if (previous.response.relatedContinuation != continuation) return
        page.sections.forEachIndexed { index, section ->
            driver.execute(
                null,
                "INSERT INTO iosCollectionSection(cacheKey, position, section) VALUES (?, ?, ?)",
                3,
            ) {
                bindString(0, encoded)
                bindLong(1, previous.sectionCount + index)
                bindString(2, iosJson.encodeToString(section))
            }.value
        }
        val next = page.relatedContinuation?.takeUnless { it == continuation }
        val response = previous.response.copy(relatedContinuation = next)
        driver.execute(
            null,
            "UPDATE iosCollectionCache SET response = ?, sectionCount = ? WHERE cacheKey = ?",
            3,
        ) {
            bindString(0, iosJson.encodeToString(response))
            bindLong(1, previous.sectionCount + page.sections.size)
            bindString(2, encoded)
        }.value
    }

    fun recordPlaylistAddition(scope: String, playlistId: String, item: IosMediaItem) {
        val keys = driver.executeQuery(
            null,
            "SELECT cacheKey FROM iosCollectionCache",
            { cursor ->
                val result = mutableListOf<IosCollectionKey>()
                while (cursor.next().value) {
                    val key = iosJson.decodeFromString<IosCollectionKey>(requireNotNull(cursor.getString(0)))
                    if (key.scope == scope && key.kind == "playlist" && key.id == playlistId) result += key
                }
                QueryResult.Value(result)
            },
            0,
        ).value
        keys.forEach { key ->
            val encoded = encodedKey(key)
            val saved = header(encoded) ?: return@forEach
            if (item.kind != "song" || saved.response.continuation != null) {
                driver.execute(null, "UPDATE iosCollectionCache SET cachedAt = 0 WHERE cacheKey = ?", 1) {
                    bindString(0, encoded)
                }.value
            } else {
                driver.execute(
                    null,
                    "INSERT INTO iosCollectionItem(cacheKey, position, item) VALUES (?, ?, ?)",
                    3,
                ) {
                    bindString(0, encoded)
                    bindLong(1, saved.itemCount)
                    bindString(2, iosJson.encodeToString(item.copy(playlistId = playlistId)))
                }.value
                driver.execute(null, "UPDATE iosCollectionCache SET itemCount = itemCount + 1, cachedAt = 0 WHERE cacheKey = ?", 1) {
                    bindString(0, encoded)
                }.value
            }
        }
    }

    fun albumArtists(id: String): List<IosArtistMetadata>? {
        val encoded = driver.executeQuery(
            null,
            "SELECT artists FROM iosAlbumMetadata WHERE albumId = ?",
            { cursor -> QueryResult.Value(if (cursor.next().value) cursor.getString(0) else null) },
            1,
        ) { bindString(0, id) }.value
        return encoded?.let { iosJson.decodeFromString<List<IosArtistMetadata>>(it) }
    }

    fun saveAlbumArtists(id: String, artists: List<IosArtistMetadata>) {
        if (artists.isEmpty()) return
        driver.execute(null, "INSERT OR IGNORE INTO iosAlbumMetadata(albumId) VALUES (?)", 1) {
            bindString(0, id)
        }.value
        driver.execute(null, "UPDATE iosAlbumMetadata SET artists = ? WHERE albumId = ?", 2) {
            bindString(0, iosJson.encodeToString(artists))
            bindString(1, id)
        }.value
    }

    fun hasAlbumDetails(id: String): Boolean = driver.executeQuery(
        null,
        "SELECT detailsSynced FROM iosAlbumMetadata WHERE albumId = ?",
        { cursor -> QueryResult.Value(cursor.next().value && cursor.getLong(0) == 1L) },
        1,
    ) { bindString(0, id) }.value

    fun albumDetailsInvalidated(id: String): Boolean = driver.executeQuery(
        null,
        "SELECT detailsSynced FROM iosAlbumMetadata WHERE albumId = ?",
        { cursor -> QueryResult.Value(cursor.next().value && cursor.getLong(0) == -1L) },
        1,
    ) { bindString(0, id) }.value

    fun invalidateAlbumDetails(id: String) {
        driver.execute(null, "INSERT OR IGNORE INTO iosAlbumMetadata(albumId) VALUES (?)", 1) {
            bindString(0, id)
        }.value
        driver.execute(null, "UPDATE iosAlbumMetadata SET detailsSynced = -1 WHERE albumId = ?", 1) {
            bindString(0, id)
        }.value
    }

    fun markAlbumDetailsSaved(id: String) {
        driver.execute(null, "INSERT OR IGNORE INTO iosAlbumMetadata(albumId) VALUES (?)", 1) {
            bindString(0, id)
        }.value
        driver.execute(null, "UPDATE iosAlbumMetadata SET detailsSynced = 1 WHERE albumId = ?", 1) {
            bindString(0, id)
        }.value
    }

    fun libraryIds(scope: String, category: String): Set<String> = driver.executeQuery(
        null,
        "SELECT itemId FROM iosLibrarySource WHERE scope = ? AND category = ?",
        { cursor ->
            val ids = mutableSetOf<String>()
            while (cursor.next().value) ids += requireNotNull(cursor.getString(0))
            QueryResult.Value(ids)
        },
        2,
    ) {
        bindString(0, scope)
        bindString(1, category)
    }.value

    fun otherAccountLibraryIds(scope: String, category: String): Set<String> = driver.executeQuery(
        null,
        "SELECT itemId FROM iosLibrarySource WHERE scope != ? AND scope != ? AND category = ?",
        { cursor ->
            val ids = mutableSetOf<String>()
            while (cursor.next().value) ids += requireNotNull(cursor.getString(0))
            QueryResult.Value(ids)
        },
        3,
    ) {
        bindString(0, scope)
        bindString(1, IOS_LOCAL_LIBRARY_SCOPE)
        bindString(2, category)
    }.value

    fun setLibrarySource(scope: String, category: String, id: String, present: Boolean) {
        val sql = if (present) {
            "INSERT OR IGNORE INTO iosLibrarySource(scope, category, itemId) VALUES (?, ?, ?)"
        } else {
            "DELETE FROM iosLibrarySource WHERE scope = ? AND category = ? AND itemId = ?"
        }
        driver.execute(null, sql, 3) {
            bindString(0, scope)
            bindString(1, category)
            bindString(2, id)
        }.value
    }

    fun replaceLibrarySource(scope: String, category: String, previous: Set<String>, current: Set<String>) {
        (previous - current).forEach { setLibrarySource(scope, category, it, present = false) }
        (current - previous).forEach { setLibrarySource(scope, category, it, present = true) }
    }
}

internal fun IosBridgeResponse.filterIosExplicit(hideExplicit: Boolean): IosBridgeResponse {
    if (!hideExplicit) return this
    return copy(
        items = items.filterNot { it.explicit },
        sections = sections.mapNotNull { section ->
            val items = section.items.filterNot { it.explicit }
            section.copy(items = items).takeIf { items.isNotEmpty() }
        },
    )
}

internal fun MuzzaDatabase.saveIosCollectionPage(
    driver: SqlDriver,
    store: IosCollectionStore,
    key: IosCollectionKey,
    page: IosBridgeResponse,
    continuation: String?,
    fetchedAt: Long,
) {
    transaction {
        val offset = store.writePage(key, page, continuation, fetchedAt) ?: return@transaction
        val collection = page.collection
        val time = now()
        when (key.kind) {
            "album" -> if (collection != null) {
                val old = albumQueries.selectById(key.id).executeAsOneOrNull()?.toModel()
                val title = collection.title.takeUnless(::isGenericIosAlbumTitle) ?: old?.title ?: collection.title
                albumQueries.upsert(
                    (old ?: AlbumEntity(id = key.id, title = title, songCount = 0, duration = 0,
                        lastUpdateTime = time)).copy(
                        title = title,
                        playlistId = collection.playlistId ?: old?.playlistId,
                        year = collection.year ?: old?.year,
                        thumbnailUrl = collection.thumbnail.takeIf(String::isNotBlank) ?: old?.thumbnailUrl,
                        lastUpdateTime = time,
                    ).toDb(),
                )
                store.saveAlbumArtists(key.id, collection.artists)
            }
            "artist" -> if (collection != null) {
                val old = artistQueries.selectById(key.id).executeAsOneOrNull()?.toModel()
                val name = collection.title.takeIf(String::isNotBlank) ?: old?.name
                    ?: throw IllegalArgumentException("The artist has no name.")
                artistQueries.upsert(
                    (old ?: ArtistEntity(id = key.id, name = name, lastUpdateTime = time)).copy(
                        name = name,
                        thumbnailUrl = collection.thumbnail.takeIf(String::isNotBlank) ?: old?.thumbnailUrl,
                        isProfile = collection.artists.firstOrNull()?.isProfile ?: old?.isProfile ?: false,
                        lastUpdateTime = time,
                    ).toDb(),
                )
            }
            "playlist" -> if (collection != null) {
                val old = playlistQueries.selectById(key.id).executeAsOneOrNull()?.toModel()
                require(old?.isLocal != true) { "A local playlist cannot be replaced by a remote playlist." }
                val name = collection.title.takeIf(String::isNotBlank) ?: old?.name
                    ?: throw IllegalArgumentException("The playlist has no name.")
                playlistQueries.upsert(
                    (old ?: PlaylistEntity(id = key.id, name = name, browseId = key.id)).copy(
                        name = name,
                        browseId = collection.playlistId ?: old?.browseId ?: key.id,
                        playlistAuthorsId = collection.artists.firstOrNull()?.id ?: old?.playlistAuthorsId,
                        playlistAuthorName = collection.artists.firstOrNull()?.name ?: old?.playlistAuthorName,
                        playlistAuthorAvatarUrl = collection.authorAvatarUrl ?: old?.playlistAuthorAvatarUrl,
                        thumbnailUrl = collection.thumbnail.takeIf(String::isNotBlank) ?: old?.thumbnailUrl,
                        isEditable = collection.isEditable,
                        radioEndpointParams = collection.radioEndpoint?.params ?: old?.radioEndpointParams,
                        description = collection.description ?: old?.description,
                        lastUpdateTime = time,
                    ).toDb(),
                )
            }
            else -> Unit
        }

        if (continuation == null && key.kind == "playlist") {
            playlistSongMapQueries.deleteByPlaylist(key.id)
        }
        if (continuation == null && key.kind == "album") {
            store.invalidateAlbumDetails(key.id)
            driver.execute(null, "DELETE FROM songAlbumMap WHERE albumId = ?", 1) {
                bindString(0, key.id)
            }.value
        }
        val songs = if (key.kind == "artist") {
            page.sections.flatMap { it.items }.filter { it.kind == "song" }
        } else {
            page.items.filter { it.kind == "song" }
        }
        val album = if (key.kind == "album") {
            albumQueries.selectById(key.id).executeAsOneOrNull()
        } else {
            null
        }
        songs.forEachIndexed { index, item ->
            val song = if (album != null) {
                item.copy(album = IosAlbumMetadata(key.id, album.title))
            } else {
                item
            }
            saveSong(song)
            when (key.kind) {
                "album" -> driver.execute(
                    null,
                    "INSERT OR REPLACE INTO songAlbumMap(songId, albumId, idx) VALUES (?, ?, ?)",
                    3,
                ) {
                    bindString(0, song.id)
                    bindString(1, key.id)
                    bindLong(2, offset + index)
                }.value
                "playlist" -> playlistSongMapQueries.insert(key.id, song.id, offset + index)
                else -> Unit
            }
        }
        if (key.kind == "album" && page.continuation == null && album != null) {
            val updated = albumQueries.selectById(key.id).executeAsOne().toModel()
            albumQueries.upsert(updated.copy(songCount = (offset + songs.size).toInt()).toDb())
            store.markAlbumDetailsSaved(key.id)
        }
    }
}
