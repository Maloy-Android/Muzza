package com.maloy.muzza

import com.maloy.innertube.YouTube
import com.maloy.innertube.models.PlaylistItem
import com.maloy.muzza.data.db.toDb
import com.maloy.muzza.data.db.toModel
import com.maloy.muzza.db.MuzzaDatabase
import com.maloy.muzza.domain.model.AlbumEntity
import com.maloy.muzza.domain.model.ArtistEntity
import com.maloy.muzza.domain.model.PlaylistEntity
import kotlinx.coroutines.CancellationException
import kotlin.time.Clock

internal data class IosLibraryReconciliation(
    val preserveLocally: Set<String>,
    val removeFromLibrary: Set<String>,
)

internal fun reconcileIosLibrary(
    existing: Set<String>,
    previousRemote: Set<String>,
    local: Set<String>,
    currentRemote: Set<String>,
    otherAccounts: Set<String> = emptySet(),
) = IosLibraryReconciliation(
    preserveLocally = existing - previousRemote - otherAccounts - currentRemote,
    removeFromLibrary = (existing intersect (previousRemote + otherAccounts)) - currentRemote - local,
)

fun syncIosLikedPlaylist(completion: (String) -> Unit) = iosRequest(completion) {
    check(!YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse) {
        "Sign in to YouTube Music first."
    }

    val scope = iosCollectionScope
    val revision = withIosDatabase { iosLibraryWriteVersion }
    val remoteItems = buildList {
        var continuation: String? = null
        val seenContinuations = mutableSetOf<String>()
        while (true) {
            val page = fetchIosPlaylistSongs(
                playlistId = "LM",
                continuation = continuation,
                setLogin = true,
                hideExplicit = false,
            )
            addAll(page.items.map { it.copy(remoteLiked = true) })
            val next = page.continuation?.takeIf(String::isNotBlank) ?: break
            check(seenContinuations.add(next)) { "YouTube returned a repeated liked songs continuation." }
            continuation = next
        }
    }.distinctBy { it.id }.reversed()

    // Metadata is cosmetic, so a failure here must not abort the song sync.
    val metadata = runCatching { YouTube.playlist("LM", setLogin = true).getOrThrow().playlist }.getOrNull()

    withIosDatabase { db ->
        check(iosCollectionScope == scope && iosLibraryWriteVersion == revision) {
            "The library changed while it was being synchronized. Try again."
        }
        db.transaction {
            if (metadata != null) db.saveIosLikedPlaylistMetadata(metadata)
            val remoteIDs = remoteItems.mapTo(mutableSetOf()) { it.id }
            val previousIDs = iosCollectionStore.libraryIds(scope, "songs")
            val localIDs = iosCollectionStore.libraryIds(IOS_LOCAL_LIBRARY_SCOPE, "songs")
            val otherIDs = iosCollectionStore.otherAccountLibraryIds(scope, "songs")
            val existing = db.songQueries.selectLiked().executeAsList()
            val changes = reconcileIosLibrary(
                existing.mapTo(mutableSetOf()) { it.id }, previousIDs, localIDs, remoteIDs, otherIDs,
            )
            changes.preserveLocally.forEach { id ->
                iosCollectionStore.setLibrarySource(IOS_LOCAL_LIBRARY_SCOPE, "songs", id, present = true)
            }
            existing.filter { it.id in changes.removeFromLibrary }.forEach { song ->
                db.saveSong(db.songToIosMediaItem(song.toModel()), liked = false)
            }
            remoteItems.forEach { item -> db.saveSong(item, liked = true) }
            iosCollectionStore.replaceLibrarySource(scope, "songs", previousIDs, remoteIDs)
        }
        db.libraryResponse()
    }
}

private fun MuzzaDatabase.saveIosLikedPlaylistMetadata(playlist: PlaylistItem) {
    val id = PlaylistEntity.LIKED_PLAYLIST_ID
    val existing = playlistQueries.selectById(id).executeAsOneOrNull()?.toModel()
    val time = now()
    playlistQueries.upsert(
        PlaylistEntity(
            id = id,
            name = playlist.title,
            playlistAuthorsId = playlist.author?.id,
            playlistAuthorName = playlist.author?.name,
            playlistAuthorAvatarUrl = playlist.authorAvatarUrl?.toIosArtworkUrl(),
            createdAt = existing?.createdAt ?: time,
            lastUpdateTime = time,
            isEditable = false,
            thumbnailUrl = playlist.thumbnail.toIosArtworkUrl().takeIf(String::isNotBlank),
            radioEndpointParams = playlist.radioEndpoint?.params,
            description = playlist.description,
            isLocal = false,
        ).toDb()
    )
}

fun syncIosCollections(completion: (String) -> Unit) = iosRequest(completion) {
    val scope = iosCollectionScope
    val revision = withIosDatabase { iosLibraryWriteVersion }
    val categories = listOf(
        "albums" to "album",
        "artists" to "artist",
        "playlists" to "playlist",
    )
    val syncedItems = mutableMapOf<String, List<IosMediaItem>>()

    for ((category, kind) in categories + ("profiles" to "artist")) {
        val items = buildList {
            var continuation: String? = null
            val seenContinuations = mutableSetOf<String>()
            while (true) {
                val page = fetchIosYouTubeLibraryPage(category, hideExplicit = false, continuation = continuation)
                addAll(page.items.filter {
                    it.kind == kind && (category != "playlists" || it.id !in setOf("LM", "SE"))
                }.map { item ->
                    if (category == "profiles") {
                        item.copy(artists = listOf(IosArtistMetadata(item.id, item.title, item.thumbnail, isProfile = true)))
                    } else {
                        item
                    }
                })
                val next = page.continuation?.takeIf(String::isNotBlank) ?: break
                check(seenContinuations.add(next)) { "YouTube returned a repeated $category continuation." }
                continuation = next
            }
        }.distinctBy { it.id }.reversed()
        syncedItems[category] = items
    }
    syncedItems["artists"] = (syncedItems.getValue("artists") + syncedItems.getValue("profiles")).distinctBy { it.id }

    withIosDatabase { db ->
        check(iosCollectionScope == scope && iosLibraryWriteVersion == revision) {
            "The library changed while it was being synchronized. Try again."
        }
        db.transaction {
            val previousIDs = categories.associate { (category, _) ->
                category to iosCollectionStore.libraryIds(scope, category)
            }
            val localIDs = categories.associate { (category, _) ->
                category to iosCollectionStore.libraryIds(IOS_LOCAL_LIBRARY_SCOPE, category)
            }
            val otherIDs = categories.associate { (category, _) ->
                category to iosCollectionStore.otherAccountLibraryIds(scope, category)
            }
            val existingIDs = mapOf(
                "albums" to db.albumQueries.selectAll().executeAsList()
                    .filter { it.bookmarkedAt != null }.mapTo(mutableSetOf()) { it.id },
                "artists" to db.artistQueries.selectAll().executeAsList()
                    .filter { it.bookmarkedAt != null }.mapTo(mutableSetOf()) { it.id },
                "playlists" to db.playlistQueries.selectAll().executeAsList()
                    .filter { it.isLocal == 0L && it.bookmarkedAt != null }.mapTo(mutableSetOf()) { it.id },
            )
            val changes = categories.associate { (category, _) ->
                category to reconcileIosLibrary(
                    existingIDs.getValue(category), previousIDs.getValue(category), localIDs.getValue(category),
                    syncedItems.getValue(category).mapTo(mutableSetOf()) { it.id },
                    otherIDs.getValue(category),
                )
            }
            categories.forEach { (category, _) ->
                syncedItems.getValue(category).forEach { item ->
                    db.saveIosLibraryCollection(item, category)
                }
                val current = syncedItems.getValue(category).mapTo(mutableSetOf()) { it.id }
                val previous = previousIDs.getValue(category)
                changes.getValue(category).preserveLocally.forEach { id ->
                    iosCollectionStore.setLibrarySource(IOS_LOCAL_LIBRARY_SCOPE, category, id, present = true)
                }
                iosCollectionStore.replaceLibrarySource(scope, category, previous, current)
            }
            val time = now()
            db.albumQueries.selectAll().executeAsList()
                .map { it.toModel() }
                .filter { it.id in changes.getValue("albums").removeFromLibrary }
                .forEach { db.albumQueries.upsert(it.copy(bookmarkedAt = null, lastUpdateTime = time).toDb()) }

            db.artistQueries.selectAll().executeAsList()
                .map { it.toModel() }
                .filter { it.id in changes.getValue("artists").removeFromLibrary }
                .forEach { db.artistQueries.upsert(it.copy(bookmarkedAt = null, lastUpdateTime = time).toDb()) }

            db.playlistQueries.selectAll().executeAsList()
                .map { it.toModel() }
                .filter { it.id in changes.getValue("playlists").removeFromLibrary }
                .forEach { db.playlistQueries.upsert(it.copy(bookmarkedAt = null, lastUpdateTime = time).toDb()) }
        }
    }

    withIosDatabase { it.libraryResponse() }
}

fun hydrateIosLibrary(completion: (String) -> Unit) =
    iosRequest(completion, initializeVisitor = false, retryWithVisitor = true) {
    check(!YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse) {
        "Sign in to YouTube Music first."
    }
    val scope = iosCollectionScope
    val revision = withIosDatabase { iosLibraryWriteVersion }
    val (albums, playlists) = withIosDatabase { db ->
        check(iosCollectionScope == scope && iosLibraryWriteVersion == revision) {
            "The library changed while it was being synchronized. Try again."
        }
        val missingAlbums = db.albumQueries.selectAll().executeAsList().filter { it.bookmarkedAt != null }.map { album ->
            IosMediaItem(
                id = album.id,
                title = album.title,
                subtitle = "",
                thumbnail = album.thumbnailUrl.orEmpty(),
                kind = "album",
                artists = iosCollectionStore.albumArtists(album.id).orEmpty(),
            )
        }.filter { item ->
            val key = iosCollectionKey("album", item.id, null)
            if (iosCollectionStore.hasCompleteItems(key)) {
                false
            } else if (iosCollectionStore.contains(key)) {
                true
            } else {
                val saved = db.cachedIosAlbumResponse(item.id)
                if (saved != null) {
                    db.transaction {
                        iosCollectionStore.writePage(
                            key, saved, continuation = null,
                            fetchedAt = Clock.System.now().epochSeconds - 8 * 24 * 60 * 60,
                        )
                    }
                }
                saved == null
            }
        }
        val missingPlaylists = db.playlistQueries.selectAll().executeAsList()
            .filter { it.isLocal == 0L && it.bookmarkedAt != null && !it.browseId.isNullOrBlank() }
            .map { playlist ->
                IosMediaItem(
                    id = requireNotNull(playlist.browseId),
                    title = playlist.name,
                    subtitle = playlist.playlistAuthorName.orEmpty(),
                    thumbnail = playlist.thumbnailUrl.orEmpty(),
                    kind = "playlist",
                )
            }
            .filter { item -> !iosCollectionStore.hasCompleteItems(iosCollectionKey("playlist", item.id, null)) }
        missingAlbums to missingPlaylists
    }
    if (albums.isEmpty() && playlists.isEmpty()) {
        return@iosRequest IosBridgeResponse()
    }
    ensureIosVisitorData()
    val failures = mutableListOf<String>()
    var consecutiveFailures = 0
    var hydratedCount = 0
    for (item in albums) {
        val key = iosCollectionKey("album", item.id, null)
        try {
            val page = YouTube.album(item.id, withSongs = true)?.getOrThrow()
                ?: throw IllegalStateException("Album details are unavailable.")
            val artists = page.album.artists.orEmpty().map {
                IosArtistMetadata(it.id, it.name, isProfile = it.isProfile)
            }.ifEmpty { item.artists }
            val response = IosBridgeResponse(
                items = page.songs.map { song ->
                    song.toIosMediaItem().copy(
                        album = IosAlbumMetadata(item.id, page.album.title),
                        artists = song.artists.takeIf { it.isNotEmpty() }?.map {
                            IosArtistMetadata(it.id, it.name, isProfile = it.isProfile)
                        } ?: artists,
                    )
                },
                collection = page.album.toIosMediaItem().copy(artists = artists),
                sections = page.otherVersions.iosItems(hideExplicit = false).takeIf { it.isNotEmpty() }
                    ?.let { listOf(IosMediaSection("Other versions", it)) }.orEmpty(),
            )
            withIosDatabase { db ->
                check(iosCollectionScope == scope && iosLibraryWriteVersion == revision &&
                    iosCollectionKey("album", item.id, null) == key) {
                    "The library changed while it was being synchronized. Try again."
                }
                db.saveIosCollectionPage(
                    iosDriver, iosCollectionStore, key,
                    response, continuation = null, fetchedAt = Clock.System.now().epochSeconds,
                )
            }
            hydratedCount++
            consecutiveFailures = 0
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (withIosDatabase {
                iosCollectionScope != scope || iosLibraryWriteVersion != revision ||
                    iosCollectionKey("album", item.id, null) != key
            }) throw error
            failures += item.title
            consecutiveFailures++
            if (consecutiveFailures >= 3) break
        }
    }
    for (item in playlists.takeIf { consecutiveFailures < 3 }.orEmpty()) {
        val key = iosCollectionKey("playlist", item.id, null)
        try {
            val first = YouTube.playlist(item.id, setLogin = true).getOrThrow()
            val songs = first.songs.iosItems(hideExplicit = false).toMutableList()
            var continuation = first.songsContinuation
            val seen = mutableSetOf<String>()
            while (continuation != null) {
                check(iosCollectionKey("playlist", item.id, null) == key) {
                    "The account or content language changed while loading this collection."
                }
                check(seen.add(continuation)) { "YouTube returned a repeated playlist continuation." }
                val page = YouTube.playlistContinuation(continuation, setLogin = true).getOrThrow()
                songs += page.songs.iosItems(hideExplicit = false)
                continuation = page.continuation
            }
            val response = IosBridgeResponse(
                items = songs.map { it.copy(playlistId = item.id) },
                collection = first.playlist.toIosMediaItem(),
                relatedContinuation = first.continuation,
            )
            withIosDatabase { db ->
                check(iosCollectionScope == scope && iosLibraryWriteVersion == revision &&
                    iosCollectionKey("playlist", item.id, null) == key) {
                    "The library changed while it was being synchronized. Try again."
                }
                db.saveIosCollectionPage(
                    iosDriver, iosCollectionStore, key,
                    response, continuation = null, fetchedAt = Clock.System.now().epochSeconds,
                )
            }
            hydratedCount++
            consecutiveFailures = 0
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (withIosDatabase {
                iosCollectionScope != scope || iosLibraryWriteVersion != revision ||
                    iosCollectionKey("playlist", item.id, null) != key
            }) throw error
            failures += item.title
            consecutiveFailures++
            if (consecutiveFailures >= 3) break
        }
    }
    check(failures.isEmpty()) { "Could not synchronize ${failures.size} library collections. Try again." }
    withIosDatabase { it.libraryResponse().copy(hydratedCount = hydratedCount) }
}

internal fun MuzzaDatabase.saveIosLibraryCollection(item: IosMediaItem, category: String) {
    val time = now()
    when (category) {
        "albums" -> {
            val existing = albumQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
            if (!hasSavedIosAlbumDetails(item.id)) saveIosAlbumArtists(item.id, item.artists)
            val title = item.title.takeUnless(::isGenericIosAlbumTitle) ?: existing?.title ?: item.title
            val album = (existing ?: AlbumEntity(
                id = item.id,
                title = title,
                songCount = 0,
                duration = 0,
                lastUpdateTime = time,
            )).copy(
                title = title,
                playlistId = item.playlistId ?: existing?.playlistId,
                thumbnailUrl = item.thumbnail.takeIf(String::isNotBlank) ?: existing?.thumbnailUrl,
                lastUpdateTime = if (
                    existing == null || existing.title != title ||
                    item.playlistId != null && existing.playlistId != item.playlistId ||
                    item.thumbnail.isNotBlank() && existing.thumbnailUrl != item.thumbnail
                ) time else existing.lastUpdateTime,
                bookmarkedAt = existing?.bookmarkedAt ?: time,
            )
            if (album != existing) albumQueries.upsert(album.toDb())
        }

        "artists" -> {
            val existing = artistQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
            val name = item.title
            val thumbnail = item.thumbnail.takeIf(String::isNotBlank) ?: existing?.thumbnailUrl
            val isProfile = item.artists.firstOrNull()?.isProfile == true
            val artist = (existing ?: ArtistEntity(
                id = item.id,
                name = name,
                lastUpdateTime = time,
            )).copy(
                name = name,
                thumbnailUrl = thumbnail,
                lastUpdateTime = if (
                    existing == null || existing.name != name || existing.thumbnailUrl != thumbnail ||
                    existing.isProfile != isProfile
                ) time else existing.lastUpdateTime,
                bookmarkedAt = existing?.bookmarkedAt ?: time,
                isProfile = isProfile,
            )
            if (artist != existing) artistQueries.upsert(artist.toDb())
        }
        "playlists" -> {
            val existing = playlistQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
            if (existing?.isLocal != true) {
                val radioParams = item.radioEndpoint?.params
                val playlist = (existing ?: PlaylistEntity(
                    id = item.id,
                    name = item.title,
                    browseId = item.id,
                    playlistAuthorsId = item.artists.firstOrNull()?.id,
                    playlistAuthorName = item.artists.firstOrNull()?.name,
                    playlistAuthorAvatarUrl = item.artists.firstOrNull()?.thumbnail,
                    isEditable = item.isEditable,
                    radioEndpointParams = item.radioEndpoint?.params,
                    isLocal = false,
                )).copy(
                    name = item.title,
                    thumbnailUrl = item.thumbnail.takeIf(String::isNotBlank) ?: existing?.thumbnailUrl,
                    lastUpdateTime = if (
                        existing == null || existing.name != item.title ||
                        item.thumbnail.isNotBlank() && existing.thumbnailUrl != item.thumbnail ||
                        radioParams != null && existing.radioEndpointParams != radioParams
                    ) time else existing.lastUpdateTime,
                    bookmarkedAt = existing?.bookmarkedAt ?: time,
                    isEditable = item.isEditable || existing?.isEditable == true,
                    playlistAuthorsId = item.artists.firstOrNull()?.id ?: existing?.playlistAuthorsId,
                    playlistAuthorName = item.artists.firstOrNull()?.name ?: existing?.playlistAuthorName,
                    playlistAuthorAvatarUrl = item.artists.firstOrNull()?.thumbnail
                        ?: existing?.playlistAuthorAvatarUrl,
                    radioEndpointParams = radioParams ?: existing?.radioEndpointParams,
                )
                if (playlist != existing) playlistQueries.upsert(playlist.toDb())
            }
        }

        else -> throw IllegalArgumentException("Unsupported library category.")
    }
}

internal fun isGenericIosAlbumTitle(title: String): Boolean {
    val normalized = title.trim()
    return normalized.isEmpty() || listOf("Open album", "Открыть альбом", "Album", "Single", "EP")
        .any { normalized.equals(it, ignoreCase = true) }
}
