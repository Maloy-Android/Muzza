package com.maloy.muzza

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import com.maloy.innertube.YouTube
import com.maloy.innertube.models.SearchSuggestions
import com.maloy.muzza.data.db.DatabaseDriverFactory
import com.maloy.muzza.data.db.toDb
import com.maloy.muzza.data.db.toModel
import com.maloy.muzza.db.MuzzaDatabase
import com.maloy.muzza.domain.model.AlbumEntity
import com.maloy.muzza.domain.model.ArtistEntity
import com.maloy.muzza.domain.model.PlaylistEntity
import com.maloy.muzza.domain.model.SongEntity
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.withContext
import kotlinx.datetime.TimeZone
import kotlinx.datetime.toLocalDateTime
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import platform.Foundation.NSUUID
import platform.Foundation.NSUserDefaults
import kotlin.time.Clock

internal val iosDriver by lazy { DatabaseDriverFactory().createDriver() }
internal val iosCollectionStore by lazy { IosCollectionStore(iosDriver) }
internal val iosListeningStore by lazy { IosListeningStore(iosDriver) }
private val iosDatabase by lazy { MuzzaDatabase(iosDriver).also { iosCollectionStore; iosListeningStore } }
private val iosDatabaseMutex = Mutex()
internal var iosLibraryWriteVersion = 0L
private const val IOS_ALBUM_ARTISTS_KEY_PREFIX = "muzza.ios.albumArtists."
private const val IOS_ALBUM_DETAILS_KEY_PREFIX = "muzza.ios.albumDetailsSynced."

internal fun saveIosAlbumArtists(albumID: String, artists: List<IosArtistMetadata>) {
    iosCollectionStore.saveAlbumArtists(albumID, artists)
}

private fun savedIosAlbumArtists(albumID: String): List<IosArtistMetadata>? {
    iosCollectionStore.albumArtists(albumID)?.let { return it }
    val key = IOS_ALBUM_ARTISTS_KEY_PREFIX + albumID
    val encoded = NSUserDefaults.standardUserDefaults.stringForKey(key) ?: return null
    val artists = iosJson.decodeFromString<List<IosArtistMetadata>>(encoded)
    if (artists.isNotEmpty()) {
        iosCollectionStore.saveAlbumArtists(albumID, artists)
    }
    return artists
}

internal fun hasSavedIosAlbumDetails(albumID: String): Boolean {
    if (iosCollectionStore.hasAlbumDetails(albumID)) return true
    if (iosCollectionStore.albumDetailsInvalidated(albumID)) return false
    val key = IOS_ALBUM_DETAILS_KEY_PREFIX + albumID
    if (NSUserDefaults.standardUserDefaults.stringForKey(key) != "1") return false
    iosCollectionStore.markAlbumDetailsSaved(albumID)
    return true
}

internal class IosDuplicateSongException : IllegalStateException("This song is already in the playlist.")

internal suspend fun <T> withIosDatabase(block: (MuzzaDatabase) -> T): T =
    withContext(Dispatchers.Default) {
        iosDatabaseMutex.withLock { block(iosDatabase) }
    }

internal fun now() = Clock.System.now().toLocalDateTime(TimeZone.currentSystemDefault())

private fun SongEntity.toIosMediaItem() = IosMediaItem(
    id = id,
    title = title,
    subtitle = artistName.orEmpty().ifBlank { "Song" },
    thumbnail = thumbnailUrl.orEmpty().toIosArtworkUrl(),
    kind = "song",
    explicit = explicit,
    duration = duration.takeIf { it >= 0 },
    downloadPath = localPath.takeIf { dateDownload != null },
)

internal fun MuzzaDatabase.songToIosMediaItem(song: SongEntity): IosMediaItem {
    val artists = songArtistMapQueries.selectArtistsBySong(song.id).executeAsList().mapNotNull { mapping ->
        artistQueries.selectById(mapping.artistId).executeAsOneOrNull()?.toModel()?.let { artist ->
            IosArtistMetadata(
                id = artist.id,
                name = artist.name,
                thumbnail = artist.thumbnailUrl,
                isProfile = artist.isProfile,
            )
        }
    }
    val album = song.albumId?.let { id ->
        val savedAlbum = albumQueries.selectById(id).executeAsOneOrNull()
        val albumArtists = artists.ifEmpty {
            song.artistName?.takeIf(String::isNotBlank)?.let { listOf(IosArtistMetadata(name = it)) }.orEmpty()
        }
        IosAlbumMetadata(
            id = id,
            title = savedAlbum?.title?.takeUnless(::isGenericIosAlbumTitle)
                ?: song.albumName?.takeUnless(::isGenericIosAlbumTitle)
                ?: savedAlbum?.title ?: song.albumName.orEmpty(),
            thumbnail = savedAlbum?.thumbnailUrl?.takeIf(String::isNotBlank) ?: song.thumbnailUrl,
            artists = albumArtists,
        )
    }
    return song.toIosMediaItem().copy(artists = artists, album = album)
}

internal fun MuzzaDatabase.saveSong(item: IosMediaItem, liked: Boolean? = null) {
    require(item.kind == "song" && item.id.isNotBlank() && item.title.isNotBlank()) {
        "Invalid song data."
    }
    val existing = songQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
    val artistNames = item.artists.map { it.name.trim() }.filter(String::isNotEmpty).distinct()
    val song = (existing ?: SongEntity(id = item.id, title = item.title)).copy(
        title = item.title,
        duration = item.duration ?: existing?.duration ?: -1,
        thumbnailUrl = item.thumbnail.takeIf(String::isNotBlank) ?: existing?.thumbnailUrl,
        artistName = artistNames.joinToString().takeIf(String::isNotBlank)
            ?: item.subtitle.takeIf { it.isNotBlank() && it != "Song" } ?: existing?.artistName,
        albumId = item.album?.id ?: existing?.albumId,
        albumName = item.album?.title?.takeUnless(::isGenericIosAlbumTitle) ?: existing?.albumName,
        liked = liked ?: existing?.liked ?: false,
        inLibrary = if (liked == true) existing?.inLibrary ?: now() else existing?.inLibrary,
        isLocal = item.id.startsWith("local:") || existing?.isLocal == true,
        isVideoSong = item.isVideoSong || existing?.isVideoSong == true,
        explicit = item.explicit || existing?.explicit == true,
    )
    songQueries.upsert(song.toDb())
    item.album?.let { albumMetadata ->
        val album = albumQueries.selectById(albumMetadata.id).executeAsOneOrNull()?.toModel()
        val albumTitle = albumMetadata.title.takeUnless(::isGenericIosAlbumTitle)
            ?: album?.title ?: albumMetadata.title
        albumQueries.upsert(
            (album ?: AlbumEntity(
                id = albumMetadata.id,
                title = albumTitle,
                songCount = 0,
                duration = 0,
                lastUpdateTime = now(),
            )).copy(
                title = albumTitle,
                thumbnailUrl = albumMetadata.thumbnail?.takeIf(String::isNotBlank)
                    ?: album?.thumbnailUrl?.takeIf(String::isNotBlank)
                    ?: item.thumbnail.takeIf(String::isNotBlank),
                lastUpdateTime = now(),
            ).toDb(),
        )
        songAlbumMapQueries.insert(item.id, albumMetadata.id, 0)
    }
    val artists = item.artists.filter { !it.id.isNullOrBlank() }
    if (artists.isNotEmpty()) {
        songArtistMapQueries.deleteForSong(item.id)
        artists.forEach { artistMetadata ->
            val id = requireNotNull(artistMetadata.id)
            val artist = artistQueries.selectById(id).executeAsOneOrNull()?.toModel()
            artistQueries.upsert(
                (artist ?: ArtistEntity(
                    id = id,
                    name = artistMetadata.name,
                    lastUpdateTime = now(),
                )).copy(
                    name = artistMetadata.name,
                    thumbnailUrl = artistMetadata.thumbnail?.takeIf(String::isNotBlank) ?: artist?.thumbnailUrl,
                    lastUpdateTime = now(),
                    isProfile = artistMetadata.isProfile || artist?.isProfile == true,
                ).toDb(),
            )
            songArtistMapQueries.insert(item.id, id)
        }
    }
}

internal fun MuzzaDatabase.libraryResponse(): IosBridgeResponse {
    val songCache = mutableMapOf<String, IosMediaItem>()
    fun mediaItem(song: SongEntity): IosMediaItem =
        songCache.getOrPut(song.id) { songToIosMediaItem(song) }
    val allSongs = songQueries.selectAll().executeAsList()
    val liked = songQueries.selectLiked().executeAsList().map { mediaItem(it.toModel()) }
    val librarySongs = allSongs
        .filter { it.inLibrary != null }
        .sortedByDescending { it.inLibrary }
        .map { mediaItem(it.toModel()) }
    val playlists = playlistQueries.selectAll().executeAsList()
        .sortedByDescending { it.bookmarkedAt ?: it.lastUpdateTime ?: it.createdAt.orEmpty() }
        .filter { it.isLocal != 0L || it.bookmarkedAt != null }.map { playlist ->
        val subtitle = if (playlist.isLocal != 0L) {
            val count = playlistSongMapQueries.countByPlaylist(playlist.id).executeAsOne()
            "$count ${if (count == 1L) "song" else "songs"}"
        } else {
            playlist.playlistAuthorName?.takeIf(String::isNotBlank) ?: "Playlist"
        }
        IosMediaItem(
            id = if (playlist.isLocal != 0L) playlist.id else playlist.browseId ?: playlist.id,
            title = playlist.name,
            subtitle = subtitle,
            thumbnail = playlist.thumbnailUrl.orEmpty(),
            kind = if (playlist.isLocal != 0L) "localPlaylist" else "playlist",
            isEditable = playlist.isEditable != 0L,
            artists = listOfNotNull(playlist.playlistAuthorsId?.let { authorId ->
                IosArtistMetadata(
                    id = authorId,
                    name = playlist.playlistAuthorName.orEmpty().ifBlank { "Artist" },
                    thumbnail = playlist.playlistAuthorAvatarUrl,
                )
            }),
            playlistId = playlist.browseId,
            playlistTitle = playlist.name,
            radioEndpoint = playlist.browseId?.let { browseId ->
                IosPlayableRadioEndpoint(playlistId = browseId, params = playlist.radioEndpointParams)
            },
        )
    }
    val albums = albumQueries.selectAll().executeAsList().filter { it.bookmarkedAt != null }.map { album ->
        val artists = savedIosAlbumArtists(album.id) ?: songAlbumMapQueries.selectByAlbum(album.id).executeAsList()
            .flatMap { albumSong ->
                songArtistMapQueries.selectArtistsBySong(albumSong.songId).executeAsList()
            }
            .distinctBy { it.artistId }
            .mapNotNull { mapping ->
                artistQueries.selectById(mapping.artistId).executeAsOneOrNull()?.let { artist ->
                    IosArtistMetadata(artist.id, artist.name, artist.thumbnailUrl, artist.isProfile != 0L)
                }
            }
        IosMediaItem(
            id = album.id,
            title = album.title,
            subtitle = artists.joinToString { it.name }.ifBlank { "Album" },
            thumbnail = album.thumbnailUrl.orEmpty(),
            kind = "album",
            playlistId = album.playlistId,
            artists = artists,
            radioEndpoint = album.playlistId?.let { IosPlayableRadioEndpoint(playlistId = it) },
        )
    }
    val artists = artistQueries.selectAll().executeAsList().filter { it.bookmarkedAt != null }.map { artist ->
        IosMediaItem(
            id = artist.id,
            title = artist.name,
            subtitle = "Artist",
            thumbnail = artist.thumbnailUrl.orEmpty(),
            kind = "artist",
            artists = listOf(IosArtistMetadata(artist.id, artist.name, artist.thumbnailUrl, artist.isProfile != 0L)),
        )
    }
    val downloads = allSongs
        .filter { it.dateDownload != null }
        .sortedByDescending { it.dateDownload }
        .map { mediaItem(it.toModel()) }
    return IosBridgeResponse(
        items = liked,
        playlists = playlists,
        albums = albums,
        artists = artists,
        downloads = downloads,
        librarySongs = librarySongs,
        recent = recentHistory(100, songCache),
    )
}

internal fun MuzzaDatabase.recentHistory(
    limit: Long,
    cachedSongs: Map<String, IosMediaItem> = emptyMap(),
): List<IosMediaItem> =
    eventQueries.selectRecentBySong(limit).executeAsList()
        .mapNotNull { event ->
            val song = cachedSongs[event.songId]
                ?: songQueries.selectById(event.songId).executeAsOneOrNull()?.toModel()?.let { songToIosMediaItem(it) }
            song?.copy(playedAt = event.timestamp)
        }

internal fun MuzzaDatabase.localPlaylistResponse(id: String): IosBridgeResponse {
    val playlist = playlistQueries.selectById(id).executeAsOneOrNull()
        ?: throw IllegalArgumentException("Playlist not found.")
    require(playlist.isLocal != 0L) { "This playlist is not stored on this device." }
    val songs = playlistSongMapQueries.selectByPlaylist(id).executeAsList().mapNotNull { entry ->
        songQueries.selectById(entry.songId).executeAsOneOrNull()?.toModel()
            ?.let { songToIosMediaItem(it) }?.copy(entryId = entry.id)
    }
    val songCount = songs.size
    return IosBridgeResponse(
        items = songs,
        collection = IosMediaItem(
            id = playlist.id,
            title = playlist.name,
            subtitle = "$songCount ${if (songCount == 1) "song" else "songs"}",
            thumbnail = playlist.thumbnailUrl.orEmpty(),
            kind = "localPlaylist",
            isEditable = playlist.isEditable != 0L,
            playlistTitle = playlist.name,
        ),
    )
}

internal fun MuzzaDatabase.cachedIosAlbumResponse(id: String): IosBridgeResponse? {
    if (!hasSavedIosAlbumDetails(id)) return null
    val album = albumQueries.selectById(id).executeAsOneOrNull() ?: return null
    val songs = songAlbumMapQueries.selectByAlbum(id).executeAsList().mapNotNull { entry ->
        songQueries.selectById(entry.songId).executeAsOneOrNull()?.toModel()?.let {
            songToIosMediaItem(it).copy(album = IosAlbumMetadata(id, album.title))
        }
    }
    if (songs.isEmpty()) return null
    val artists = savedIosAlbumArtists(id).orEmpty()
    return IosBridgeResponse(
        items = songs,
        collection = IosMediaItem(
            id = id,
            title = album.title,
            subtitle = artists.joinToString { it.name }.ifBlank { "Album" },
            thumbnail = album.thumbnailUrl.orEmpty(),
            kind = "album",
            artists = artists,
            playlistId = album.playlistId,
            year = album.year?.toInt(),
        ),
    )
}

internal fun MuzzaDatabase.libraryFilterResponse(driver: SqlDriver, hideExplicit: Boolean): IosBridgeResponse {
    val libraryArtists = driver.executeQuery(
        null,
        """
        SELECT artist.id, artist.name, artist.thumbnailUrl, artist.isProfile,
               SUM(CASE WHEN ? = 1 AND song.explicit != 0 THEN 0 ELSE 1 END)
        FROM artist
        JOIN songArtistMap ON songArtistMap.artistId = artist.id
        JOIN song ON song.id = songArtistMap.songId
        WHERE song.inLibrary IS NOT NULL AND artist.id GLOB 'UC*'
        GROUP BY artist.id
        ORDER BY artist.rowid DESC
        """.trimIndent(),
        { cursor ->
            val artists = mutableListOf<IosMediaItem>()
            while (cursor.next().value) {
                val id = requireNotNull(cursor.getString(0))
                val name = requireNotNull(cursor.getString(1))
                val thumbnail = cursor.getString(2)
                artists += IosMediaItem(
                    id = id,
                    title = name,
                    subtitle = "Artist",
                    thumbnail = thumbnail.orEmpty(),
                    kind = "artist",
                    artists = listOf(
                        IosArtistMetadata(id, name, thumbnail, isProfile = requireNotNull(cursor.getLong(3)) != 0L),
                    ),
                    songCountText = requireNotNull(cursor.getLong(4)).toString(),
                )
            }
            QueryResult.Value(artists)
        },
        1,
    ) { bindLong(0, if (hideExplicit) 1L else 0L) }.value

    val playlists = playlistQueries.selectAll().executeAsList().map { playlist ->
        val isLocal = playlist.isLocal != 0L
        val item = IosMediaItem(
            id = if (isLocal) playlist.id else playlist.browseId ?: playlist.id,
            title = playlist.name,
            subtitle = "",
            thumbnail = "",
            kind = if (isLocal) "localPlaylist" else "playlist",
        )
        Triple(item, playlist.bookmarkedAt != null, isLocal && playlist.browseId == null)
    }
    return IosBridgeResponse(
        sections = listOf(
            IosMediaSection(title = "", items = libraryArtists, sourceKey = "library-artists"),
            IosMediaSection(
                title = "",
                items = playlists.filter { it.second }.map { it.first },
                sourceKey = "liked-playlists",
            ),
            IosMediaSection(
                title = "",
                items = playlists.filter { it.third }.map { it.first },
                sourceKey = "local-playlists",
            ),
        ),
    )
}

fun fetchIosLibraryFilters(hideExplicit: Boolean, completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db -> db.libraryFilterResponse(iosDriver, hideExplicit) }
}

fun fetchIosLibrary(completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { it.libraryResponse() }
}

fun fetchIosHistory(completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        IosBridgeResponse(recent = db.recentHistory(Int.MAX_VALUE.toLong()))
    }
}

fun importIosLikes(json: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val items = iosJson.decodeFromString<List<IosMediaItem>>(json).distinctBy { it.id }
    withIosDatabase { db ->
        db.transaction {
            items.forEach {
                db.saveSong(it, liked = true)
                iosCollectionStore.setLibrarySource(IOS_LOCAL_LIBRARY_SCOPE, "songs", it.id, present = true)
            }
        }
        iosLibraryWriteVersion++
        db.libraryResponse()
    }
}

fun setIosSongLiked(json: String, liked: Boolean, syncRemote: Boolean, completion: (String) -> Unit) =
    iosRequest(
        completion,
        initializeVisitor = syncRemote && !YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse,
    ) {
    val item = iosJson.decodeFromString<IosMediaItem>(json)
    require(item.kind == "song" && item.id.isNotBlank() && item.title.isNotBlank()) { "Invalid song data." }
    val scope = iosCollectionScope
    val syncToAccount = syncRemote && !YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse
    if (syncToAccount) {
        YouTube.likeVideo(item.id, liked).getOrThrow()
    }
    withIosDatabase { db ->
        check(iosCollectionScope == scope) { "The account changed while updating the library." }
        db.transaction {
            db.saveSong(item, liked)
            val savedLocally = db.songQueries.selectById(item.id).executeAsOneOrNull()
                ?.toModel()?.inLibrary != null
            iosCollectionStore.setLibrarySource(
                IOS_LOCAL_LIBRARY_SCOPE, "songs", item.id, present = savedLocally
            )
            if (syncToAccount) {
                iosCollectionStore.setLibrarySource(scope, "songs", item.id, liked)
            }
        }
        iosLibraryWriteVersion++
        db.libraryResponse()
    }
}

internal fun MuzzaDatabase.setSongsInLibrary(
    items: List<IosMediaItem>,
    saved: Boolean,
    collectionStore: IosCollectionStore,
) {
    require(items.all { it.kind == "song" && it.id.isNotBlank() && it.title.isNotBlank() }) {
        "Invalid song data."
    }
    transaction {
        for (item in items.distinctBy { it.id }) {
            saveSong(item)
            val existing = songQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
            checkNotNull(existing) { "Song could not be saved in the library." }
            songQueries.updateInLibrary(
                if (saved) existing.inLibrary?.toString() ?: now().toString() else null,
                item.id,
            )
            collectionStore.setLibrarySource(
                IOS_LOCAL_LIBRARY_SCOPE,
                "songs",
                item.id,
                present = saved,
            )
        }
    }
}

fun setIosSongInLibrary(json: String, saved: Boolean, completion: (String) -> Unit) =
    iosLocalRequest(completion) {
        val item = iosJson.decodeFromString<IosMediaItem>(json)
        withIosDatabase { db ->
            db.setSongsInLibrary(listOf(item), saved, iosCollectionStore)
            iosLibraryWriteVersion++
            db.libraryResponse()
        }
    }

fun setIosSongsInLibrary(json: String, saved: Boolean, completion: (String) -> Unit) =
    iosLocalRequest(completion) {
        val items = iosJson.decodeFromString<List<IosMediaItem>>(json)
        require(items.isNotEmpty()) { "No songs were selected." }
        withIosDatabase { db ->
            db.setSongsInLibrary(items, saved, iosCollectionStore)
            iosLibraryWriteVersion++
            db.libraryResponse()
        }
    }

fun setIosCollectionSaved(json: String, saved: Boolean, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val item = iosJson.decodeFromString<IosMediaItem>(json)
    require(item.id.isNotBlank() && item.title.isNotBlank()) { "Invalid collection data." }
    withIosDatabase { db ->
        db.transaction {
            val time = now()
            when (item.kind) {
                "album" -> {
                    val existing = db.albumQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
                    require(saved || existing != null) { "Album not found in the library." }
                    if (!hasSavedIosAlbumDetails(item.id)) saveIosAlbumArtists(item.id, item.artists)
                    val title = item.title.takeUnless(::isGenericIosAlbumTitle) ?: existing?.title ?: item.title
                    val album = (existing ?: AlbumEntity(
                        id = item.id, title = title, songCount = 0, duration = 0, lastUpdateTime = time,
                    )).copy(
                        title = title,
                        playlistId = item.playlistId ?: existing?.playlistId,
                        year = item.year ?: existing?.year,
                        thumbnailUrl = item.thumbnail.takeIf(String::isNotBlank) ?: existing?.thumbnailUrl,
                        lastUpdateTime = time,
                        bookmarkedAt = if (saved) time else null,
                    )
                    db.albumQueries.upsert(album.toDb())
                }
                "artist" -> {
                    val existing = db.artistQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
                    require(saved || existing != null) { "Artist not found in the library." }
                    val artist = (existing ?: ArtistEntity(
                        id = item.id, name = item.title, lastUpdateTime = time,
                    )).copy(
                        name = item.title,
                        thumbnailUrl = item.thumbnail.takeIf(String::isNotBlank) ?: existing?.thumbnailUrl,
                        isProfile = item.artists.firstOrNull()?.isProfile ?: existing?.isProfile ?: false,
                        lastUpdateTime = time,
                        bookmarkedAt = if (saved) time else null,
                    )
                    db.artistQueries.upsert(artist.toDb())
                }
                "playlist" -> {
                    val existing = db.playlistQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
                    require(saved || existing != null) { "Playlist not found in the library." }
                    val playlist = (existing ?: PlaylistEntity(
                        id = item.id, name = item.title, browseId = item.id,
                        isEditable = item.isEditable, isLocal = false,
                    )).copy(
                        name = item.title,
                        thumbnailUrl = item.thumbnail.takeIf(String::isNotBlank) ?: existing?.thumbnailUrl,
                        playlistAuthorsId = item.artists.firstOrNull()?.id ?: existing?.playlistAuthorsId,
                        playlistAuthorName = item.artists.firstOrNull()?.name ?: existing?.playlistAuthorName,
                        playlistAuthorAvatarUrl = item.authorAvatarUrl ?: existing?.playlistAuthorAvatarUrl,
                        description = item.description ?: existing?.description,
                        radioEndpointParams = item.radioEndpoint?.params ?: existing?.radioEndpointParams,
                        lastUpdateTime = time,
                        bookmarkedAt = if (saved) time else null,
                        isEditable = item.isEditable || existing?.isEditable == true,
                    )
                    db.playlistQueries.upsert(playlist.toDb())
                }
                else -> throw IllegalArgumentException("This collection cannot be saved.")
            }
            val category = when (item.kind) {
                "album" -> "albums"
                "artist" -> "artists"
                else -> "playlists"
            }
            iosCollectionStore.setLibrarySource(IOS_LOCAL_LIBRARY_SCOPE, category, item.id, saved)
        }
        iosLibraryWriteVersion++
        db.libraryResponse()
    }
}

fun migrateIosListeningHistory(eventsJson: String, recentJson: String, completion: (String) -> Unit) =
    iosLocalRequest(completion) {
        withIosDatabase { db ->
            db.migrateIosListeningHistory(iosListeningStore, eventsJson, recentJson)
            IosBridgeResponse()
        }
    }

fun fetchIosListeningStatistics(cutoff: Double, allTime: Boolean, completion: (String) -> Unit) =
    iosLocalRequest(completion) {
        withIosDatabase {
            IosBridgeResponse(listeningStatistics = iosListeningStore.statistics(if (allTime) null else cutoff))
        }
    }

fun fetchIosRecentPlayedAt(completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { IosBridgeResponse(recentPlayedAt = iosListeningStore.recentPlayedAt()) }
}

fun restoreIosRecentPlayedAt(json: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val timestamps = iosJson.decodeFromString<Map<String, Double>>(json)
    withIosDatabase { db ->
        db.transaction { iosListeningStore.replaceRecentPlayedAt(timestamps) }
        IosBridgeResponse()
    }
}

fun recordIosPlay(json: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val play = iosJson.decodeFromString<IosListeningPlay>(json)
    withIosDatabase { db ->
        db.recordIosListeningPlay(iosListeningStore, play)
        val playedAt = iosListeningTimestamp(play.playedAt)
        val recentlyPlayed = db.songQueries.selectById(play.item.id).executeAsOneOrNull()
            ?.toModel()
            ?.let { db.songToIosMediaItem(it).copy(playedAt = playedAt) }
            ?: throw IllegalStateException("The played song was not saved to the library.")
        IosBridgeResponse(recent = listOf(recentlyPlayed))
    }
}

fun clearIosHistory(completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        db.clearIosListeningHistory(iosListeningStore)
        IosBridgeResponse()
    }
}

private val downloadFilename = Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\.m4a$")

internal fun MuzzaDatabase.markDownload(item: IosMediaItem, filename: String) {
    require(downloadFilename.matches(filename)) { "Invalid download filename." }
    transaction {
        saveSong(item)
        val song = songQueries.selectById(item.id).executeAsOne().toModel()
        require(!song.isLocal) { "A local song cannot be downloaded." }
        require(song.dateDownload == null) { "This song is already downloaded." }
        songQueries.upsert(song.copy(localPath = filename, dateDownload = now()).toDb())
    }
}

internal fun MuzzaDatabase.clearDownload(id: String) {
    transaction {
        val song = songQueries.selectById(id).executeAsOneOrNull()?.toModel()
            ?: throw IllegalArgumentException("Song not found.")
        require(song.dateDownload != null && !song.isLocal) { "Song is not downloaded." }
        songQueries.upsert(song.copy(localPath = null, dateDownload = null).toDb())
    }
}

fun fetchIosDownload(id: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    require(id.isNotBlank()) { "Missing song identifier." }
    withIosDatabase { db ->
        val song = db.songQueries.selectById(id).executeAsOneOrNull()?.toModel()
        if (song?.dateDownload == null) {
            IosBridgeResponse()
        } else {
            check(!song.localPath.isNullOrBlank()) { "The downloaded audio has no file path." }
            IosBridgeResponse(items = listOf(db.songToIosMediaItem(song)))
        }
    }
}

fun markIosDownload(json: String, filename: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val item = iosJson.decodeFromString<IosMediaItem>(json)
    withIosDatabase { db ->
        db.markDownload(item, filename)
        db.libraryResponse()
    }
}

fun clearIosDownload(id: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        db.clearDownload(id)
        db.libraryResponse()
    }
}

fun fetchIosLocalPlaylist(id: String, hideExplicit: Boolean, completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { it.localPlaylistResponse(id).filterIosExplicit(hideExplicit) }
}

fun fetchIosLikedPlaylist(hideExplicit: Boolean, completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        val songs = db.songQueries.selectLiked().executeAsList()
            .map { db.songToIosMediaItem(it.toModel()) }
        val stored = db.playlistQueries.selectById(PlaylistEntity.LIKED_PLAYLIST_ID).executeAsOneOrNull()
        val author = stored?.playlistAuthorName?.takeIf(String::isNotBlank)?.let {
            IosArtistMetadata(stored.playlistAuthorsId, it)
        }
        IosBridgeResponse(
            items = songs.filter { !hideExplicit || !it.explicit },
            collection = IosMediaItem(
                id = "liked-songs",
                title = stored?.name?.takeIf(String::isNotBlank) ?: "Liked Songs",
                subtitle = author?.name ?: "${songs.size} ${if (songs.size == 1) "song" else "songs"}",
                thumbnail = stored?.thumbnailUrl.orEmpty(),
                kind = "likedPlaylist",
                artists = listOfNotNull(author),
                playlistId = "LM",
                description = stored?.description,
                songCountText = "${songs.size} ${if (songs.size == 1) "song" else "songs"}",
                authorAvatarUrl = stored?.playlistAuthorAvatarUrl,
            ),
        )
    }
}

fun fetchIosLikedPlaylistRadio(completion: (String) -> Unit) = iosRequest(completion) {
    check(!YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse) {
        "Sign in to YouTube Music first."
    }
    val endpoint = YouTube.playlist("LM").getOrThrow().playlist.radioEndpoint
        ?: throw IllegalStateException("YouTube did not provide a radio endpoint for this playlist.")
    IosBridgeResponse(radioEndpoint = endpoint)
}

fun fetchIosTopPlaylist(completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        IosBridgeResponse(
            items = db.eventQueries.selectTopSongIds(50).executeAsList().mapNotNull { id ->
                db.songQueries.selectById(id).executeAsOneOrNull()?.toModel()?.let { db.songToIosMediaItem(it) }
            }
        )
    }
}

fun createIosPlaylist(name: String, syncToYouTube: Boolean, completion: (String) -> Unit) = iosRequest(
    completion,
    initializeVisitor = syncToYouTube && !YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse,
    retryWithVisitor = false,
) {
    val title = name.trim()
    require(title.isNotEmpty() && title.length <= 120) { "Enter a playlist name of up to 120 characters." }
    val scope = iosCollectionScope
    val browseId = if (syncToYouTube) {
        check(!YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse) {
            "Sign in to YouTube Music to create a synchronized playlist."
        }
        withContext(Dispatchers.Default) { YouTube.createPlaylist(title) }.takeIf(String::isNotBlank)
            ?: throw IllegalStateException("YouTube did not return a playlist identifier.")
    } else {
        null
    }
    withIosDatabase { db ->
        check(!syncToYouTube || iosCollectionScope == scope) {
            "The account changed while creating the playlist."
        }
        val time = now()
        val playlist = PlaylistEntity(
            id = browseId ?: "LP_${NSUUID().UUIDString}",
            name = title,
            browseId = browseId,
            createdAt = time,
            lastUpdateTime = time,
            isEditable = true,
            bookmarkedAt = if (browseId != null) time else null,
            isLocal = browseId == null,
        )
        db.playlistQueries.upsert(playlist.toDb())
        iosLibraryWriteVersion++
        db.libraryResponse()
    }
}

internal fun MuzzaDatabase.renameLocalPlaylist(id: String, name: String) {
    val title = name.trim()
    require(title.isNotEmpty() && title.length <= 120) { "Enter a playlist name of up to 120 characters." }
    val playlist = playlistQueries.selectById(id).executeAsOneOrNull()?.toModel()
        ?: throw IllegalArgumentException("Playlist not found.")
    require(playlist.isLocal && playlist.isEditable) { "Playlist cannot be edited." }
    playlistQueries.upsert(playlist.copy(name = title, lastUpdateTime = now()).toDb())
}

fun renameIosPlaylist(id: String, name: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        db.renameLocalPlaylist(id, name)
        iosLibraryWriteVersion++
        db.libraryResponse()
    }
}

internal fun MuzzaDatabase.reorderLocalPlaylist(driver: SqlDriver, id: String, entryIds: List<Long>) {
    transaction {
        val playlist = playlistQueries.selectById(id).executeAsOneOrNull()
            ?: throw IllegalArgumentException("Playlist not found.")
        require(playlist.isLocal != 0L && playlist.isEditable != 0L) { "Playlist cannot be edited." }
        val entries = playlistSongMapQueries.selectByPlaylist(id).executeAsList()
        val selected = entryIds.toSet()
        require(selected.size == entryIds.size && entries.map { it.id }.containsAll(selected)) {
            "The playlist order is invalid."
        }
        val ordered = entryIds.iterator()
        entries.map { if (it.id in selected) ordered.next() else it.id }.forEachIndexed { index, entryId ->
            driver.execute(null, "UPDATE playlistSongMap SET position = ? WHERE id = ? AND playlistId = ?", 3) {
                bindLong(0, index.toLong())
                bindLong(1, entryId)
                bindString(2, id)
            }
        }
    }
    driver.notifyListeners("playlistSongMap")
}

fun reorderIosPlaylist(id: String, entriesJson: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val entries = iosJson.decodeFromString<List<Long>>(entriesJson)
    withIosDatabase { db ->
        db.reorderLocalPlaylist(iosDriver, id, entries)
        iosLibraryWriteVersion++
        db.localPlaylistResponse(id)
    }
}

fun addIosSongToPlaylist(
    id: String,
    json: String,
    allowDuplicate: Boolean,
    completion: (String) -> Unit,
) = iosRequest(completion, initializeVisitor = false, retryWithVisitor = false) {
    val item = iosJson.decodeFromString<IosMediaItem>(json)
    val playlist = withIosDatabase { db ->
        val playlist = db.playlistQueries.selectById(id).executeAsOneOrNull()?.toModel()
            ?: db.playlistQueries.selectAll().executeAsList().firstOrNull { it.browseId == id }?.toModel()
            ?: throw IllegalArgumentException("Playlist not found.")
        require(playlist.isEditable) { "Playlist cannot be edited." }
        playlist
    }
    if (!playlist.isLocal) {
        check(!YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse) {
            "Sign in to YouTube Music to add songs to this playlist."
        }
        ensureIosVisitorData()
        val scope = iosCollectionScope
        YouTube.addToPlaylist(playlist.browseId ?: playlist.id, item.id).getOrThrow()
        try {
            withIosDatabase { db ->
                check(iosCollectionScope == scope) { "The account changed while updating the playlist." }
                db.transaction {
                    if (item.kind == "song") {
                        db.saveSong(item)
                        val position = db.playlistSongMapQueries.countByPlaylist(playlist.id).executeAsOne()
                        db.playlistSongMapQueries.insert(playlist.id, item.id, position)
                    }
                    iosCollectionStore.recordPlaylistAddition(
                        scope, (playlist.browseId ?: playlist.id).removePrefix("VL"), item,
                    )
                }
                iosLibraryWriteVersion++
                db.libraryResponse()
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw IllegalStateException(
                "The item was added to YouTube, but the local playlist could not be updated. Refresh the playlist.",
                error,
            )
        }
    } else {
        withIosDatabase { db ->
            db.transaction {
                require(playlist.isLocal) { "Playlist cannot be edited." }
                val songs = db.playlistSongMapQueries.selectByPlaylist(id).executeAsList()
                if (!allowDuplicate && songs.any { it.songId == item.id }) throw IosDuplicateSongException()
                db.saveSong(item)
                val position = (songs.maxOfOrNull { it.position } ?: -1L) + 1
                db.playlistSongMapQueries.insert(id, item.id, position)
            }
            iosLibraryWriteVersion++
            db.libraryResponse()
        }
    }
}

internal fun MuzzaDatabase.removeLocalPlaylistEntry(driver: SqlDriver, id: String, entryId: Long) {
    transaction {
        val playlist = playlistQueries.selectById(id).executeAsOneOrNull()
            ?: throw IllegalArgumentException("Playlist not found.")
        require(playlist.isLocal != 0L && playlist.isEditable != 0L) { "Playlist cannot be edited." }
        require(playlistSongMapQueries.selectByPlaylist(id).executeAsList().any { it.id == entryId }) {
            "Song not found in this playlist."
        }
        driver.execute(null, "DELETE FROM playlistSongMap WHERE id = ? AND playlistId = ?", 2) {
            bindLong(0, entryId)
            bindString(1, id)
        }
    }
    driver.notifyListeners("playlistSongMap")
}

fun removeIosSongFromPlaylist(id: String, entryId: Long, completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        db.removeLocalPlaylistEntry(iosDriver, id, entryId)
        iosLibraryWriteVersion++
        db.localPlaylistResponse(id)
    }
}

fun deleteIosPlaylist(id: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        db.transaction {
            val playlist = db.playlistQueries.selectById(id).executeAsOneOrNull()
                ?: throw IllegalArgumentException("Playlist not found.")
            require(playlist.isLocal != 0L && playlist.isEditable != 0L) { "Playlist cannot be deleted." }
            db.playlistSongMapQueries.deleteByPlaylist(id)
            db.playlistQueries.delete(id)
        }
        iosLibraryWriteVersion++
        db.libraryResponse()
    }
}

fun fetchIosRecentActivity(hideExplicit: Boolean, completion: (String) -> Unit) = iosRequest(completion) {
    val page = com.maloy.innertube.YouTube.libraryRecentActivity().getOrThrow()
    IosBridgeResponse(items = page.items.take(9).drop(1).iosItems(hideExplicit))
}

// Mirrors Android HomeViewModel's recent-play, artist, and related-song recommendation flow.
fun fetchIosSimilar(hideExplicit: Boolean, completion: (String) -> Unit) = iosRequest(completion) {
    val cutoff = iosListeningTimestamp(
        Clock.System.now().toEpochMilliseconds() / 1_000.0 - 978_307_200.0 - 14 * 24 * 60 * 60,
    )
    val (artists, songs) = withIosDatabase { db ->
        val artists = iosListeningStore.mostPlayedArtistIds(cutoff, 10)
            .mapNotNull { db.artistQueries.selectById(it).executeAsOneOrNull()?.toModel() }
            .filter { it.isYouTubeArtist }
            .shuffled()
            .take(3)
            .map { IosArtistMetadata(it.id, it.name, it.thumbnailUrl, it.isProfile) }
        val songs = iosListeningStore.mostPlayedSongIds(cutoff, 10)
            .mapNotNull { id ->
                db.songQueries.selectById(id).executeAsOneOrNull()?.toModel()?.let { db.songToIosMediaItem(it) }
            }
            .filter { it.album != null }
            .shuffled()
            .take(2)
        artists to songs
    }
    val sections = kotlinx.coroutines.coroutineScope {
        val artistJobs = artists.map { artist ->
            async {
                val artistId = artist.id ?: return@async null
                val page = com.maloy.innertube.YouTube.artist(artistId).getOrNull() ?: return@async null
                val items = page.sections.getOrNull(page.sections.size - 2)?.items.orEmpty() +
                    page.sections.lastOrNull()?.items.orEmpty()
                val header = IosMediaItem(
                    id = artistId,
                    title = artist.name,
                    subtitle = "",
                    thumbnail = (page.artist.thumbnail.takeIf { it.isNotBlank() } ?: artist.thumbnail.orEmpty())
                        .toIosArtworkUrl(),
                    kind = "artist",
                )
                items.iosItems(hideExplicit).shuffled().takeIf { it.isNotEmpty() }?.let {
                    IosMediaSection(
                        title = artist.name,
                        items = it,
                        moreItem = header,
                        sourceKey = "browse:$artistId:",
                    )
                }
            }
        }
        val songJobs = songs.map { song ->
            async {
                val endpoint = com.maloy.innertube.YouTube
                    .next(com.maloy.innertube.models.WatchEndpoint(videoId = song.id))
                    .getOrNull()?.relatedEndpoint ?: return@async null
                val related = com.maloy.innertube.YouTube.related(endpoint).getOrNull() ?: return@async null
                val items = related.songs.shuffled().take(8) +
                    related.albums.shuffled().take(4) +
                    related.artists.shuffled().take(4) +
                    related.playlists.shuffled().take(4)
                val header = IosMediaItem(
                    id = song.album!!.id,
                    title = song.title,
                    subtitle = "",
                    thumbnail = song.thumbnail,
                    kind = "album",
                )
                items.iosItems(hideExplicit).shuffled().takeIf { it.isNotEmpty() }?.let {
                    IosMediaSection(
                        title = song.title,
                        items = it,
                        moreItem = header,
                        sourceKey = "similar-song:${song.id}",
                    )
                }
            }
        }
        (artistJobs + songJobs).awaitAll().filterNotNull().shuffled()
    }
    IosBridgeResponse(sections = sections)
}

// Android HomeViewModel.loadLocalData: recent non-liked songs used as Speed dial filler.
fun fetchIosQuickPicks(hideExplicit: Boolean, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val items = withIosDatabase { db ->
        db.songQueries.selectQuickPicks().executeAsList()
            .mapNotNull { db.songToIosMediaItem(it.toModel()) }
    }.filter { !hideExplicit || !it.explicit }.shuffled().take(20)
    IosBridgeResponse(items = items)
}

// Android HomeViewModel.loadLocalData: liked songs sorted by least total play time.
fun fetchIosForgottenFavorites(hideExplicit: Boolean, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val items = withIosDatabase { db ->
        db.songQueries.selectForgottenFavorites().executeAsList()
            .mapNotNull { db.songToIosMediaItem(it.toModel()) }
    }.filter { !hideExplicit || !it.explicit }.shuffled().take(20)
    IosBridgeResponse(items = items)
}

// Android HomeViewModel.getDailyDiscover: one related recommendation per liked-song seed.
fun fetchIosDailyDiscover(hideExplicit: Boolean, completion: (String) -> Unit) = iosRequest(completion) {
    val seeds = withIosDatabase { db ->
        db.songQueries.selectLiked().executeAsList().map { it.toModel() }
    }.shuffled().distinctBy { it.id }.take(5)
    if (seeds.isEmpty()) return@iosRequest IosBridgeResponse()
    val items = kotlinx.coroutines.coroutineScope {
        seeds.map { seed ->
            this.async {
                val endpoint = com.maloy.innertube.YouTube
                    .next(com.maloy.innertube.models.WatchEndpoint(videoId = seed.id))
                    .getOrNull()?.relatedEndpoint ?: return@async null
                val related = com.maloy.innertube.YouTube.related(endpoint).getOrNull() ?: return@async null
                val recommendation = related.songs
                    .filter { !it.isVideoSong && !it.explicit }
                    .shuffled()
                    .firstOrNull { it.id != seed.id } ?: return@async null
                recommendation.toIosMediaItem().copy(subtitle = "Similar to ${seed.title}")
            }
        }.awaitAll().filterNotNull()
    }.filter { !hideExplicit || !it.explicit }.distinctBy { it.id }.shuffled()
    IosBridgeResponse(items = items)
}

// Android HomeViewModel.getCommunityPlaylists: non-YouTube playlists from top artists/songs.
fun fetchIosCommunityPlaylists(hideExplicit: Boolean, completion: (String) -> Unit) = iosRequest(completion) {
    val top = withIosDatabase { db ->
        iosListeningStore.topRemoteSongIds(15).mapNotNull { id ->
            db.songQueries.selectById(id).executeAsOneOrNull()?.toModel()?.let { db.songToIosMediaItem(it) }
        }
    }
    val artistSeeds = top.flatMap { it.artists }.filter { it.id?.startsWith("UC") == true }
        .distinctBy { it.id }.shuffled().take(3)
    val songSeeds = top.shuffled().take(2)
    fun com.maloy.innertube.models.PlaylistItem.isCommunityPlaylist(seedArtistName: String?): Boolean {
        if (id.startsWith("RD") || id.startsWith("OLAK")) return false
        val authorName = author?.name ?: return true
        return authorName != "YouTube Music" && authorName != "YouTube" &&
            authorName != "Playlist" && authorName != seedArtistName
    }

    val candidates = kotlinx.coroutines.coroutineScope {
        val artistJobs = artistSeeds.map { artist ->
            this.async {
                val page = com.maloy.innertube.YouTube.artist(artist.id!!).getOrNull() ?: return@async emptyList()
                page.sections.flatMap { section ->
                    section.items.filterIsInstance<com.maloy.innertube.models.PlaylistItem>()
                        .filter { it.isCommunityPlaylist(artist.name) }
                }
            }
        }
        val songJobs = songSeeds.map { song ->
            this.async {
                val endpoint = com.maloy.innertube.YouTube
                    .next(com.maloy.innertube.models.WatchEndpoint(videoId = song.id))
                    .getOrNull()?.relatedEndpoint ?: return@async emptyList()
                val related = com.maloy.innertube.YouTube.related(endpoint).getOrNull() ?: return@async emptyList()
                related.playlists.filter { it.isCommunityPlaylist(null) }
            }
        }
        (artistJobs + songJobs).awaitAll().flatten()
    }
    val uniqueCandidates = candidates.distinctBy { it.id }.shuffled().take(5)
    val items = kotlinx.coroutines.coroutineScope {
        uniqueCandidates.map { playlist ->
            this.async {
                val page = com.maloy.innertube.YouTube.playlist(playlist.id).getOrNull() ?: return@async null
                if (page.songs.take(10).isEmpty()) return@async null
                val base = playlist.toIosMediaItem()
                val songCountText = page.playlist.songCountText ?: playlist.songCountText
                (if (songCountText != null) base.copy(subtitle = songCountText) else base)
                    .copy(playlistId = playlist.id)
            }
        }.awaitAll().filterNotNull()
    }.shuffled()
    IosBridgeResponse(items = items)
}

private fun com.maloy.muzza.db.SearchHistory.toIosHistoryItem() = IosMediaItem(
    id = id.toString(), title = query, subtitle = "", thumbnail = "", kind = "history",
)

// Mirrors Android's search suggestions: history (all when empty, top 3 matching otherwise),
// online query suggestions and recommended items.
fun fetchIosSearchSuggestions(query: String, hideExplicit: Boolean, completion: (String) -> Unit) =
    iosRequest(completion, initializeVisitor = false, retryWithVisitor = true) {
        try {
            val text = query.trim()
            val history = withIosDatabase { db ->
                db.searchHistoryQueries.selectAll().executeAsList()
                    .filter { text.isEmpty() || it.query.contains(text, ignoreCase = true) }
                    .let { if (text.isEmpty()) it else it.take(3) }
                    .map { it.toIosHistoryItem() }
            }
            if (text.isEmpty()) return@iosRequest IosBridgeResponse(items = history)
            val result: Result<SearchSuggestions> = try {
                ensureIosVisitorData()
                YouTube.searchSuggestions(text)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                Result.failure(error)
            }
            val failure = result.exceptionOrNull()
            if (failure is CancellationException) throw failure
            if (failure != null && failure !is Exception) throw failure
            val page = if (failure == null) result.getOrThrow() else null
            val suggestions = page?.queries.orEmpty()
                .filter { q -> history.none { it.title == q } }
                .map { IosMediaItem(id = it, title = it, subtitle = "", thumbnail = "", kind = "query") }
            IosBridgeResponse(
                items = history + suggestions,
                sections = listOf(IosMediaSection("", page?.recommendedItems.orEmpty().iosItems(hideExplicit))),
                suggestionsError = failure?.let {
                    it.message?.takeIf(String::isNotBlank) ?: it::class.simpleName ?: "Unknown error"
                },
            )
        } catch (error: CancellationException) {
            IosBridgeResponse(errorCode = "search_suggestions_cancelled")
        }
}

fun addIosSearchHistory(query: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    val text = query.trim()
    if (text.isNotEmpty()) withIosDatabase { it.searchHistoryQueries.insert(text) }
    IosBridgeResponse()
}

fun deleteIosSearchHistory(id: String, completion: (String) -> Unit) = iosLocalRequest(completion) {
    withIosDatabase { db ->
        if (id.isEmpty()) db.searchHistoryQueries.deleteAll()
        else db.searchHistoryQueries.delete(id.toLong())
    }
    IosBridgeResponse()
}
