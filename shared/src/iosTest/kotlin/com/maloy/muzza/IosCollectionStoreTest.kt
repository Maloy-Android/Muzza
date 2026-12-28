@file:OptIn(kotlinx.cinterop.ExperimentalForeignApi::class)

package com.maloy.muzza

import app.cash.sqldelight.driver.native.inMemoryDriver
import co.touchlab.sqliter.DatabaseFileContext
import co.touchlab.sqliter.databaseFileExists
import com.maloy.muzza.data.db.createIosDatabaseDriver
import com.maloy.muzza.data.db.toDb
import com.maloy.muzza.data.db.toModel
import com.maloy.muzza.db.MuzzaDatabase
import com.maloy.muzza.domain.model.SongEntity
import com.maloy.muzza.domain.model.ArtistEntity
import com.maloy.muzza.domain.model.PlaylistEntity
import kotlinx.datetime.LocalDateTime
import platform.Foundation.NSUUID
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class IosCollectionStoreTest {
    private val key = IosCollectionKey("account-a", "US:en", "playlist", "PL123", "")
    private val playlist = IosMediaItem("PL123", "Playlist", "Creator", "", "playlist", playlistId = "PL123")
    private val song = IosMediaItem("song-1", "Song", "Artist", "", "song")

    @Test
    fun batchLibraryUpdateIsAtomicAndDeduplicated() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosCollectionStore(driver)
            val second = song.copy(id = "song-2", title = "Second")
            assertFailsWith<IllegalArgumentException> {
                db.setSongsInLibrary(listOf(song, second.copy(title = "")), true, store)
            }
            assertNull(db.songQueries.selectById(song.id).executeAsOneOrNull())

            db.setSongsInLibrary(listOf(song, song, second), true, store)
            assertNotNull(db.songQueries.selectById(song.id).executeAsOne().toModel().inLibrary)
            assertNotNull(db.songQueries.selectById(second.id).executeAsOne().toModel().inLibrary)
            db.setSongsInLibrary(listOf(song, second), false, store)
            assertNull(db.songQueries.selectById(song.id).executeAsOne().toModel().inLibrary)
            assertNull(db.songQueries.selectById(second.id).executeAsOne().toModel().inLibrary)
        } finally {
            driver.close()
        }
    }

    @Test
    fun reopeningRemovesArtistPagesButKeepsAlbumAndPlaylistPages() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val store = IosCollectionStore(driver)
            val artistKey = key.copy(kind = "artist", id = "artist")
            val artistItemsKey = key.copy(kind = "artistItems", id = "artist", params = "albums")
            val albumKey = key.copy(kind = "album", id = "album")
            val page = IosBridgeResponse(items = listOf(song))
            for (pageKey in listOf(key, artistKey, artistItemsKey, albumKey)) {
                store.writePage(pageKey, page, continuation = null, fetchedAt = 123)
            }
            val reopened = IosCollectionStore(driver)
            assertNull(reopened.load(artistKey))
            assertNull(reopened.load(artistItemsKey))
            assertNotNull(reopened.load(key))
            assertNotNull(reopened.load(albumKey))
        } finally {
            driver.close()
        }
    }

    @Test
    fun collectionAndTracksSurviveReopeningAndStayScoped() {
        val name = "muzza-collection-test-${NSUUID().UUIDString}.db"
        try {
            val first = createIosDatabaseDriver(name)
            try {
                val db = MuzzaDatabase(first)
                val store = IosCollectionStore(first)
                val page = IosBridgeResponse(
                    collection = playlist,
                    items = listOf(song, song.copy(id = "explicit", explicit = true)),
                    continuation = "next",
                )
                db.saveIosCollectionPage(first, store, key, page, continuation = null, fetchedAt = 123)
                assertTrue(store.contains(key))
                assertFalse(store.hasCompleteItems(key))
            } finally {
                first.close()
            }

            val second = createIosDatabaseDriver(name)
            try {
                val db = MuzzaDatabase(second)
                val store = IosCollectionStore(second)
                val saved = assertNotNull(store.load(key))
                assertEquals(123L, saved.cachedAt)
                assertEquals(listOf("song-1", "explicit"), saved.items.map { it.id })
                assertEquals(listOf("song-1"), saved.filterIosExplicit(true).items.map { it.id })
                assertEquals(listOf("song-1", "explicit"), db.playlistSongMapQueries
                    .selectByPlaylist("PL123").executeAsList().map { it.songId })
                assertNull(store.load(key.copy(scope = "account-b")))
                assertNull(store.load(key.copy(locale = "RU:ru")))
                assertEquals("Song", db.songQueries.selectById("song-1").executeAsOne().title)
            } finally {
                second.close()
            }
        } finally {
            DatabaseFileContext.deleteDatabase(name)
            assertFalse(DatabaseFileContext.databaseFileExists(name))
        }
    }

    @Test
    fun continuationIsStoredOnceAndFailedRefreshDoesNotEraseData() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosCollectionStore(driver)
            db.saveIosCollectionPage(
                driver, store, key, IosBridgeResponse(collection = playlist, items = listOf(song), continuation = "next"),
                continuation = null, fetchedAt = 100,
            )
            val nextPage = IosBridgeResponse(items = listOf(song.copy(id = "song-2")))
            db.saveIosCollectionPage(driver, store, key, nextPage, continuation = "next", fetchedAt = 200)
            db.saveIosCollectionPage(driver, store, key, nextPage, continuation = "next", fetchedAt = 300)
            assertTrue(store.hasCompleteItems(key))
            assertEquals(100L, store.load(key)?.cachedAt)
            assertEquals(listOf("song-1", "song-2"), store.load(key)?.items?.map { it.id })
            assertEquals(2, db.playlistSongMapQueries.selectByPlaylist("PL123").executeAsList().size)

            val partialRefresh = IosBridgeResponse(collection = playlist, items = listOf(song), continuation = "more")
            assertTrue(store.needsCompleteRefresh(key, partialRefresh))
            assertFailsWith<IllegalStateException> {
                db.saveIosCollectionPage(
                    driver, store, key, partialRefresh, continuation = null, fetchedAt = 350,
                )
            }
            assertEquals(listOf("song-1", "song-2"), store.load(key)?.items?.map { it.id })
            assertFailsWith<IllegalStateException> {
                db.saveIosCollectionPage(
                    driver, store, key, IosBridgeResponse(collection = playlist), continuation = null, fetchedAt = 400,
                )
            }
            assertEquals(listOf("song-1", "song-2"), store.load(key)?.items?.map { it.id })
        } finally {
            driver.close()
        }
    }

    @Test
    fun refreshedCollectionsReplaceCachedTracksWhenFirstPageGrows() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosCollectionStore(driver)
            val albumKey = key.copy(kind = "album", id = "album-1")
            val album = IosMediaItem("album-1", "Album", "Artist", "", "album")
            db.saveIosCollectionPage(
                driver, store, albumKey,
                IosBridgeResponse(collection = album, items = listOf(song), continuation = "old-next"),
                continuation = null, fetchedAt = 100,
            )

            val refreshedFirstPage = IosBridgeResponse(
                collection = album,
                items = listOf(song, song.copy(id = "song-2")),
                continuation = "new-next",
            )
            assertTrue(store.needsCompleteRefresh(albumKey, refreshedFirstPage))

            db.saveIosCollectionPage(
                driver, store, albumKey,
                IosBridgeResponse(collection = album, items = listOf(song.copy(id = "song-2"), song.copy(id = "song-3"))),
                continuation = null, fetchedAt = 200,
            )
            assertEquals(
                listOf("song-2", "song-3"),
                db.songAlbumMapQueries.selectByAlbum("album-1").executeAsList().map { it.songId },
            )
            assertEquals(listOf("song-2", "song-3"), store.load(albumKey)?.items?.map { it.id })

            val artistTracksKey = key.copy(kind = "artistItems", id = "artist-1")
            db.saveIosCollectionPage(
                driver, store, artistTracksKey,
                IosBridgeResponse(
                    sections = listOf(IosMediaSection("Albums", listOf(album))),
                    continuation = "old-next",
                ),
                continuation = null, fetchedAt = 100,
            )
            assertTrue(
                store.needsCompleteRefresh(
                    artistTracksKey,
                    IosBridgeResponse(
                        sections = listOf(IosMediaSection("Albums", listOf(album))),
                        continuation = "new-next",
                    ),
                )
            )
        } finally {
            driver.close()
        }
    }

    @Test
    fun collectionWriteRollsBackWhenASongIsInvalid() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosCollectionStore(driver)
            assertFailsWith<IllegalArgumentException> {
                db.saveIosCollectionPage(
                    driver, store, key,
                    IosBridgeResponse(collection = playlist, items = listOf(song, song.copy(id = ""))),
                    continuation = null, fetchedAt = 100,
                )
            }
            assertNull(store.load(key))
            assertNull(db.playlistQueries.selectById("PL123").executeAsOneOrNull())
            assertNull(db.songQueries.selectById("song-1").executeAsOneOrNull())
        } finally {
            driver.close()
        }
    }

    @Test
    fun albumMappingsAndLikedDateArePreserved() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosCollectionStore(driver)
            val likedAt = LocalDateTime.parse("2020-01-02T03:04:05")
            db.songQueries.upsert(SongEntity(id = song.id, title = song.title, liked = true, inLibrary = likedAt).toDb())
            val albumKey = key.copy(kind = "album", id = "album-1")
            val artists = listOf(IosArtistMetadata("artist-1", "Album artist"))
            val album = IosMediaItem("album-1", "Album", "Album artist", "", "album", artists = artists)
            db.saveIosCollectionPage(
                driver, store, albumKey,
                IosBridgeResponse(collection = album, items = listOf(song, song.copy(id = "song-2"))),
                continuation = null, fetchedAt = 100,
            )
            db.saveSong(song, liked = true)
            assertEquals(likedAt.toString(), db.songQueries.selectById(song.id).executeAsOne().inLibrary)
            assertEquals(listOf("song-1", "song-2"), db.songAlbumMapQueries
                .selectByAlbum("album-1").executeAsList().map { it.songId })
            assertEquals(artists, store.albumArtists("album-1"))
            assertTrue(store.hasAlbumDetails("album-1"))
        } finally {
            driver.close()
        }
    }

    @Test
    fun incompleteAlbumReplacementInvalidatesDatabaseFallbackUntilLastPage() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosCollectionStore(driver)
            val albumKey = key.copy(kind = "album", id = "album-1")
            val album = IosMediaItem("album-1", "Album", "Artist", "", "album")
            db.saveIosCollectionPage(
                driver, store, albumKey, IosBridgeResponse(collection = album, items = listOf(song)),
                continuation = null, fetchedAt = 100,
            )
            assertTrue(store.hasAlbumDetails(albumKey.id))
            val otherLocale = albumKey.copy(locale = "RU:ru")
            db.saveIosCollectionPage(
                driver, store, otherLocale,
                IosBridgeResponse(collection = album, items = listOf(song), continuation = "next"),
                continuation = null, fetchedAt = 200,
            )
            assertFalse(store.hasAlbumDetails(albumKey.id))
            assertTrue(store.albumDetailsInvalidated(albumKey.id))
            db.saveIosCollectionPage(
                driver, store, otherLocale, IosBridgeResponse(items = listOf(song.copy(id = "song-2"))),
                continuation = "next", fetchedAt = 300,
            )
            assertTrue(store.hasAlbumDetails(albumKey.id))
            assertFalse(store.albumDetailsInvalidated(albumKey.id))
        } finally {
            driver.close()
        }
    }

    @Test
    fun artistItemsCacheKeepsExplicitItemsAndRejectsUnexpectedEmptyRefresh() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosCollectionStore(driver)
            val artistKey = key.copy(kind = "artistItems", id = "artist-more", params = "albums")
            val explicit = song.copy(id = "explicit", explicit = true)
            val page = IosBridgeResponse(sections = listOf(IosMediaSection("Songs", listOf(song, explicit))))
            db.saveIosCollectionPage(driver, store, artistKey, page, null, 100)
            assertEquals(listOf(song), store.load(artistKey)?.filterIosExplicit(true)?.sections?.single()?.items)
            assertEquals(listOf(song, explicit), store.load(artistKey)?.sections?.single()?.items)
            assertNull(store.load(artistKey.copy(params = "other")))
            assertFailsWith<IllegalStateException> {
                db.saveIosCollectionPage(driver, store, artistKey, IosBridgeResponse(), null, 200)
            }
            assertEquals(page.sections, store.load(artistKey)?.sections)
        } finally {
            driver.close()
        }
    }

    @Test
    fun incompleteSongMetadataDoesNotReplaceAlbumTitleOrArtwork() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.saveSong(song.copy(
                thumbnail = "album-art",
                album = IosAlbumMetadata("album-1", "Original album"),
                artists = listOf(IosArtistMetadata("artist-1", "Original artist")),
            ))
            db.saveSong(song.copy(
                thumbnail = "track-art",
                subtitle = "Similar to another song",
                album = IosAlbumMetadata("album-1", "Open album"),
                artists = listOf(IosArtistMetadata("artist-1", "Original artist")),
            ))
            val album = db.albumQueries.selectById("album-1").executeAsOne()
            assertEquals("Original album", album.title)
            assertEquals("album-art", album.thumbnailUrl)
            assertEquals("Original artist", db.songQueries.selectById(song.id).executeAsOne().artistName)
            assertEquals("Original album", db.songQueries.selectById(song.id).executeAsOne().albumName)
        } finally {
            driver.close()
        }
    }

    @Test
    fun bookmarkedProfileKeepsItsProfileType() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val time = now()
            db.artistQueries.upsert(
                ArtistEntity(id = "profile", name = "Profile", lastUpdateTime = time, bookmarkedAt = time, isProfile = true).toDb(),
            )
            assertTrue(db.libraryResponse().artists.single().artists.single().isProfile)
        } finally {
            driver.close()
        }
    }

    @Test
    fun incompleteSyncMetadataDoesNotDisableAnEditablePlaylist() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.playlistQueries.upsert(
                PlaylistEntity(id = "PL123", name = "Playlist", browseId = "PL123", isEditable = true).toDb(),
            )
            db.saveIosLibraryCollection(playlist.copy(isEditable = false), "playlists")
            assertEquals(1L, db.playlistQueries.selectById("PL123").executeAsOne().isEditable)
        } finally {
            driver.close()
        }
    }

    @Test
    fun libraryReconciliationKeepsLocalAndRemovesOnlyPreviouslySyncedEntries() {
        val result = reconcileIosLibrary(
            existing = setOf("legacy-local", "local-and-remote", "removed-remote", "still-remote"),
            previousRemote = setOf("local-and-remote", "removed-remote", "still-remote"),
            local = setOf("local-and-remote"),
            currentRemote = setOf("still-remote", "new-remote"),
        )
        assertEquals(setOf("legacy-local"), result.preserveLocally)
        assertEquals(setOf("removed-remote"), result.removeFromLibrary)
        val changedAccount = reconcileIosLibrary(
            existing = setOf("foreign", "saved-locally", "legacy"),
            previousRemote = emptySet(),
            local = setOf("saved-locally"),
            currentRemote = emptySet(),
            otherAccounts = setOf("foreign", "saved-locally"),
        )
        assertEquals(setOf("legacy"), changedAccount.preserveLocally)
        assertEquals(setOf("foreign"), changedAccount.removeFromLibrary)
    }

    @Test
    fun librarySourcesRemainSeparatedByAccount() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val store = IosCollectionStore(driver)
            store.setLibrarySource("account-a", "songs", "remote", present = true)
            store.setLibrarySource(IOS_LOCAL_LIBRARY_SCOPE, "songs", "local", present = true)
            assertEquals(setOf("remote"), store.libraryIds("account-a", "songs"))
            assertEquals(setOf("remote"), store.otherAccountLibraryIds("account-b", "songs"))
            assertEquals(setOf("local"), store.libraryIds(IOS_LOCAL_LIBRARY_SCOPE, "songs"))
            store.replaceLibrarySource("account-a", "songs", setOf("remote"), setOf("new"))
            assertEquals(setOf("new"), store.libraryIds("account-a", "songs"))
            assertEquals(setOf("local"), store.libraryIds(IOS_LOCAL_LIBRARY_SCOPE, "songs"))
        } finally {
            driver.close()
        }
    }

    @Test
    fun addingToCachedPlaylistUpdatesCompletePagesAndExpiresPartialOnes() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosCollectionStore(driver)
            val partialKey = key.copy(locale = "RU:ru")
            db.transaction {
                store.writePage(key, IosBridgeResponse(collection = playlist, items = listOf(song)), null, 100)
                store.writePage(partialKey, IosBridgeResponse(collection = playlist, continuation = "next"), null, 100)
                store.recordPlaylistAddition("account-a", "PL123", song.copy(id = "song-2"))
            }
            assertEquals(listOf("song-1", "song-2"), store.load(key)?.items?.map { it.id })
            assertEquals(0L, store.load(key)?.cachedAt)
            assertEquals(0L, store.load(partialKey)?.cachedAt)
            assertEquals("next", store.load(partialKey)?.continuation)
        } finally {
            driver.close()
        }
    }

    @Test
    fun relatedPagesAreNotStoredTwice() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosCollectionStore(driver)
            val section = IosMediaSection("Similar", listOf(playlist))
            db.transaction {
                store.writePage(
                    key, IosBridgeResponse(collection = playlist, relatedContinuation = "related"), null, 100,
                )
                val related = IosBridgeResponse(sections = listOf(section), relatedContinuation = "next")
                store.writeRelatedPage(key, related, "related")
                store.writeRelatedPage(key, related, "related")
            }
            assertEquals(listOf(section), store.load(key)?.sections)
            assertEquals("next", store.load(key)?.relatedContinuation)
        } finally {
            driver.close()
        }
    }
}
