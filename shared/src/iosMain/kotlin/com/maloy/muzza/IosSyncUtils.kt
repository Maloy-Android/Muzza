package com.maloy.muzza

import com.maloy.innertube.YouTube
import com.maloy.innertube.models.PlaylistItem
import com.maloy.muzza.data.db.toDb
import com.maloy.muzza.data.db.toModel
import com.maloy.muzza.db.MuzzaDatabase
import com.maloy.muzza.domain.model.AlbumEntity
import com.maloy.muzza.domain.model.ArtistEntity
import com.maloy.muzza.domain.model.PlaylistEntity

fun syncIosLikedPlaylist(completion: (String) -> Unit) = iosRequest(completion) {
    check(!YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse) {
        "Sign in to YouTube Music first."
    }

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
        db.transaction {
            if (metadata != null) db.saveIosLikedPlaylistMetadata(metadata)
            val remoteIDs = remoteItems.mapTo(mutableSetOf()) { it.id }
            db.songQueries.selectLiked().executeAsList().forEach { existing ->
                if (existing.id !in remoteIDs) {
                    db.saveSong(db.songToIosMediaItem(existing.toModel()), liked = false)
                }
            }
            remoteItems.forEach { item -> db.saveSong(item, liked = true) }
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
    val categories = listOf(
        "albums" to "album",
        "artists" to "artist",
        "playlists" to "playlist",
    )
    val syncedItems = mutableMapOf<String, List<IosMediaItem>>()

    for ((category, kind) in categories) {
        val items = buildList {
            var continuation: String? = null
            val seenContinuations = mutableSetOf<String>()
            while (true) {
                val page = fetchIosYouTubeLibraryPage(category, hideExplicit = false, continuation = continuation)
                addAll(page.items.filter { it.kind == kind && (category != "playlists" || it.id !in setOf("LM", "SE")) })
                val next = page.continuation?.takeIf(String::isNotBlank) ?: break
                check(seenContinuations.add(next)) { "YouTube returned a repeated $category continuation." }
                continuation = next
            }
        }.distinctBy { it.id }.reversed()
        syncedItems[category] = items
    }

    withIosDatabase { db ->
        db.transaction {
            categories.forEach { (category, _) ->
                syncedItems.getValue(category).forEach { item ->
                    db.saveIosLibraryCollection(item, category)
                }
            }
            val time = now()
            val syncedAlbums = syncedItems.getValue("albums").mapTo(mutableSetOf()) { it.id }
            db.albumQueries.selectAll().executeAsList()
                .map { it.toModel() }
                .filter { it.bookmarkedAt != null && it.id !in syncedAlbums }
                .forEach { db.albumQueries.upsert(it.copy(bookmarkedAt = null, lastUpdateTime = time).toDb()) }

            val syncedArtists = syncedItems.getValue("artists").mapTo(mutableSetOf()) { it.id }
            db.artistQueries.selectAll().executeAsList()
                .map { it.toModel() }
                .filter { it.bookmarkedAt != null && it.id !in syncedArtists }
                .forEach { db.artistQueries.upsert(it.copy(bookmarkedAt = null, lastUpdateTime = time).toDb()) }

            val syncedPlaylists = syncedItems.getValue("playlists").mapTo(mutableSetOf()) { it.id }
            db.playlistQueries.selectAll().executeAsList()
                .map { it.toModel() }
                .filter { !it.isLocal && it.bookmarkedAt != null && it.id !in syncedPlaylists }
                .forEach { db.playlistQueries.upsert(it.copy(bookmarkedAt = null, lastUpdateTime = time).toDb()) }
        }
        db.libraryResponse()
    }

    for (item in syncedItems.getValue("albums")) {
        val albumPage = YouTube.album(item.id, withSongs = true)?.getOrThrow()
            ?: throw IllegalStateException("Album details are unavailable for ${item.title}.")
        val albumMetadata = item.copy(
            playlistId = albumPage.album.playlistId,
            thumbnail = albumPage.album.thumbnail.ifBlank { item.thumbnail },
        )
        val albumArtists = albumPage.album.artists.orEmpty().map { artist ->
            IosArtistMetadata(artist.id, artist.name, isProfile = artist.isProfile)
        }
        saveIosAlbumArtists(item.id, albumArtists.ifEmpty { item.artists })
        withIosDatabase { db ->
            db.transaction {
                db.saveIosLibraryCollection(albumMetadata, "albums")
                albumPage.songs.forEach { song ->
                    val mediaItem = song.toIosMediaItem().copy(
                        album = IosAlbumMetadata(albumPage.album.id, albumPage.album.title),
                        artists = song.artists.takeIf { it.isNotEmpty() }?.map { artist ->
                            IosArtistMetadata(artist.id, artist.name, isProfile = artist.isProfile)
                        } ?: albumArtists,
                    )
                    db.saveSong(mediaItem)
                }
            }
        }
    }

    withIosDatabase { it.libraryResponse() }
}

private fun MuzzaDatabase.saveIosLibraryCollection(item: IosMediaItem, category: String) {
    val time = now()
    when (category) {
        "albums" -> {
            val existing = albumQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
            saveIosAlbumArtists(item.id, item.artists)
            val album = (existing ?: AlbumEntity(
                id = item.id,
                title = item.title,
                songCount = 0,
                duration = 0,
                lastUpdateTime = time,
            )).copy(
                title = item.title,
                playlistId = item.playlistId ?: existing?.playlistId,
                thumbnailUrl = item.thumbnail.takeIf(String::isNotBlank) ?: existing?.thumbnailUrl,
                lastUpdateTime = time,
                bookmarkedAt = time,
            )
            albumQueries.upsert(album.toDb())
        }
        "artists" -> {
            val existing = artistQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
            val artist = (existing ?: ArtistEntity(
                id = item.id,
                name = item.title,
                lastUpdateTime = time,
            )).copy(
                name = item.title,
                thumbnailUrl = item.thumbnail.takeIf(String::isNotBlank) ?: existing?.thumbnailUrl,
                lastUpdateTime = time,
                bookmarkedAt = time,
                isProfile = item.artists.firstOrNull()?.isProfile == true,
            )
            artistQueries.upsert(artist.toDb())
        }
        "playlists" -> {
            val existing = playlistQueries.selectById(item.id).executeAsOneOrNull()?.toModel()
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
                lastUpdateTime = time,
                bookmarkedAt = time,
                isEditable = item.isEditable,
                playlistAuthorsId = item.artists.firstOrNull()?.id ?: existing?.playlistAuthorsId,
                playlistAuthorName = item.artists.firstOrNull()?.name ?: existing?.playlistAuthorName,
                playlistAuthorAvatarUrl = item.artists.firstOrNull()?.thumbnail
                    ?: existing?.playlistAuthorAvatarUrl,
                radioEndpointParams = item.radioEndpoint?.params ?: existing?.radioEndpointParams,
            )
            playlistQueries.upsert(playlist.toDb())
        }
        else -> throw IllegalArgumentException("Unsupported library category.")
    }
}
