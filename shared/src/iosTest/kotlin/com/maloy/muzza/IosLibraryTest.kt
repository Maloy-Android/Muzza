@file:OptIn(kotlinx.cinterop.ExperimentalForeignApi::class)

package com.maloy.muzza

import app.cash.sqldelight.driver.native.inMemoryDriver
import com.maloy.muzza.data.db.createIosDatabaseDriver
import com.maloy.muzza.data.db.toDb
import com.maloy.muzza.db.MuzzaDatabase
import com.maloy.muzza.domain.model.PlaylistEntity
import com.maloy.muzza.domain.model.SongEntity
import co.touchlab.sqliter.DatabaseFileContext
import co.touchlab.sqliter.databaseFileExists
import platform.Foundation.NSUUID
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Clock

class IosLibraryTest {
    private val item = IosMediaItem(
        id = "song-1",
        title = "Song",
        subtitle = "Artist",
        thumbnail = "https://example.org/cover",
        kind = "song",
    )

    @Test
    fun likesPersistAndKeepExistingSongData() {
        val name = "muzza-library-test-${NSUUID().UUIDString}.db"
        try {
            val first = createIosDatabaseDriver(name)
            try {
                val db = MuzzaDatabase(first)
                db.songQueries.upsert(SongEntity(id = item.id, title = "Old title", totalPlayTime = 42).toDb())
                db.saveSong(item, liked = true)
            } finally {
                first.close()
            }

            val second = createIosDatabaseDriver(name)
            try {
                val db = MuzzaDatabase(second)
                val saved = db.songQueries.selectById(item.id).executeAsOne()
                assertEquals(1L, saved.liked)
                assertEquals(42L, saved.totalPlayTime)
                assertEquals("Artist", saved.artistName)
                assertEquals(listOf(item.id), db.libraryResponse().items.map { it.id })
                db.saveSong(item, liked = false)
                assertEquals(0L, db.songQueries.selectById(item.id).executeAsOne().liked)
                assertTrue(db.libraryResponse().items.isEmpty())
            } finally {
                second.close()
            }
        } finally {
            DatabaseFileContext.deleteDatabase(name)
            check(!DatabaseFileContext.databaseFileExists(name)) { "Could not remove the test database." }
        }
    }

    @Test
    fun librarySongIncludesAlbumArtworkAndArtistMetadata() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.saveSong(
                item.copy(
                    album = IosAlbumMetadata(id = "album-1", title = "Album"),
                    artists = listOf(IosArtistMetadata(id = "artist-1", name = "Artist")),
                ),
                liked = true,
            )

            val album = db.libraryResponse().librarySongs!!.single().album!!
            assertEquals("Album", album.title)
            assertEquals("https://example.org/cover", album.thumbnail)
            assertEquals(listOf("Artist"), album.artists.map { it.name })

            db.saveSong(item.copy(
                album = IosAlbumMetadata(id = "album-1", title = "Real title", thumbnail = "album-art"),
            ))
            val updated = db.libraryResponse().librarySongs!!.single().album!!
            assertEquals("Real title", updated.title)
            assertEquals("album-art", updated.thumbnail)
            assertEquals(listOf("Artist"), updated.artists.map { it.name })
        } finally {
            driver.close()
        }
    }

    @Test
    fun libraryAlbumFallsBackToTrackArtistWhenArtistHasNoId() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.saveSong(item.copy(album = IosAlbumMetadata("album-1", "Record")), liked = true)

            val album = db.libraryResponse().librarySongs!!.single().album!!
            assertEquals("Record", album.title)
            assertEquals(item.thumbnail, album.thumbnail)
            assertEquals(listOf("Artist"), album.artists.map { it.name })
        } finally {
            driver.close()
        }
    }

    @Test
    fun recentHistoryMatchesLibraryResponseForSavedAndUnsavedSongs() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.saveSong(item, liked = true)
            db.saveSong(item.copy(id = "song-2", title = "Other"))
            db.eventQueries.insert(item.id, "2001-01-01T00:00:01", 0)
            db.eventQueries.insert("song-2", "2001-01-01T00:00:02", 0)
            db.eventQueries.insert(item.id, "2001-01-01T00:00:03", 0)
            db.eventQueries.insert("missing", "2001-01-01T00:00:04", 0)

            val recent = db.recentHistory(100)
            assertEquals(listOf(item.id, "song-2"), recent.map { it.id })
            assertEquals("2001-01-01T00:00:03", recent.first().playedAt)
            assertEquals(recent, db.libraryResponse().recent)
        } finally {
            driver.close()
        }
    }

    @Test
    fun librarySongsCanBeSavedWithoutLikingAndLikesEnterTheLibrary() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.saveSong(item)
            db.songQueries.updateInLibrary(now().toString(), item.id)

            val libraryOnly = db.libraryResponse()
            assertTrue(libraryOnly.items.isEmpty())
            assertEquals(listOf(item.id), libraryOnly.librarySongs?.map { it.id })

            db.songQueries.updateInLibrary(null, item.id)
            db.saveSong(item, liked = true)
            val liked = db.libraryResponse()
            assertEquals(listOf(item.id), liked.items.map { it.id })
            assertEquals(listOf(item.id), liked.librarySongs?.map { it.id })
        } finally {
            driver.close()
        }
    }

    @Test
    fun similarSeedsUseAndroidsFourteenDayPlaytimeRanking() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosListeningStore(driver)
            val now = Clock.System.now().toEpochMilliseconds() / 1_000.0 - 978_307_200.0
            val cutoff = iosListeningTimestamp(now - 14 * 24 * 60 * 60)
            var eventNumber = 0

            fun record(id: String, artist: IosArtistMetadata, playedAt: Double, playTime: Long) {
                eventNumber += 1
                db.recordIosListeningPlay(
                    store,
                    IosListeningPlay(
                        eventID = "similar-$eventNumber",
                        item = item.copy(id = id, artists = listOf(artist)),
                        playedAt = playedAt,
                        playTime = playTime,
                    ),
                )
            }

            val heavyArtist = IosArtistMetadata("UC-heavy", "Heavy")
            val frequentArtist = IosArtistMetadata("UC-frequent", "Frequent")
            record("heavy", heavyArtist, now - 60, 10_000)
            record("frequent", frequentArtist, now - 50, 4_000)
            record("frequent", frequentArtist, now - 40, 4_000)
            record("old", IosArtistMetadata("UC-old", "Old"), now - 20 * 24 * 60 * 60, 50_000)

            assertEquals(
                listOf("heavy", "frequent"),
                store.mostPlayedSongIds(cutoff, 10).take(2),
            )
            assertEquals(
                listOf("UC-heavy", "UC-frequent"),
                store.mostPlayedArtistIds(cutoff, 10).take(2),
            )
        } finally {
            driver.close()
        }
    }

    @Test
    fun failedImportRollsBackAllSongs() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            assertFailsWith<IllegalArgumentException> {
                db.transaction {
                    db.saveSong(item, liked = true)
                    db.saveSong(item.copy(id = ""), liked = true)
                }
            }
            assertNull(db.songQueries.selectById(item.id).executeAsOneOrNull())
        } finally {
            driver.close()
        }
    }

    @Test
    fun likedSongsKeepAlbumAndArtistNavigationMetadata() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.saveSong(
                item.copy(
                    album = IosAlbumMetadata("album-1", "Album"),
                    artists = listOf(IosArtistMetadata("artist-1", "Artist")),
                ),
                liked = true,
            )

            val saved = db.libraryResponse().items.single()
            assertEquals(
                IosAlbumMetadata(
                    "album-1", "Album", thumbnail = item.thumbnail,
                    artists = listOf(IosArtistMetadata("artist-1", "Artist")),
                ),
                saved.album,
            )
            assertEquals(listOf(IosArtistMetadata("artist-1", "Artist")), saved.artists)
        } finally {
            driver.close()
        }
    }

    @Test
    fun localPlaylistReturnsItsStoredSongs() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.playlistQueries.upsert(PlaylistEntity(id = "LP_test", name = "Test", isLocal = true).toDb())
            db.saveSong(item)
            db.playlistSongMapQueries.insert("LP_test", item.id, 0)
            db.playlistSongMapQueries.insert("LP_test", item.id, 1)
            val playlistResponse = db.localPlaylistResponse("LP_test")
            val entries = playlistResponse.items
            assertEquals("Test", playlistResponse.collection?.title)
            assertEquals("2 songs", playlistResponse.collection?.subtitle)
            assertEquals("localPlaylist", playlistResponse.collection?.kind)
            assertEquals(listOf(item.id, item.id), entries.map { it.id })
            val firstEntry = requireNotNull(entries.first().entryId)
            val secondEntry = requireNotNull(entries.last().entryId)
            db.removeLocalPlaylistEntry(driver, "LP_test", firstEntry)
            assertEquals(listOf(secondEntry), db.localPlaylistResponse("LP_test").items.map { it.entryId })
            assertEquals(listOf("LP_test"), db.libraryResponse().playlists.map { it.id })
        } finally {
            driver.close()
        }
    }

    @Test
    fun libraryArtistFilterIncludesUnlikedLibrarySongs() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val artist = IosArtistMetadata("UC_library", "Library artist")
            val unliked = item.copy(id = "unliked", artists = listOf(artist))
            db.saveSong(unliked, liked = true)
            db.saveSong(unliked, liked = false)
            db.saveSong(item.copy(id = "explicit", explicit = true, artists = listOf(artist)), liked = true)
            db.saveSong(
                item.copy(id = "outside", artists = listOf(IosArtistMetadata("UC_outside", "Outside"))),
            )
            db.saveSong(
                item.copy(
                    id = "profile",
                    artists = listOf(IosArtistMetadata("UC_profile", "Profile", isProfile = true)),
                ),
                liked = true,
            )
            db.saveSong(item.copy(id = "profile-other", artists = listOf(IosArtistMetadata("UC_profile", "Profile"))))

            fun artists(hideExplicit: Boolean) = db.libraryFilterResponse(driver, hideExplicit)
                .sections.single { it.sourceKey == "library-artists" }.items

            val allArtists = artists(false).associateBy { it.id }
            assertEquals(setOf("UC_library", "UC_profile"), allArtists.keys)
            assertEquals("2", allArtists.getValue("UC_library").songCountText)
            assertEquals(true, allArtists.getValue("UC_profile").artists.single().isProfile)
            assertEquals("1", artists(true).single { it.id == "UC_library" }.songCountText)
        } finally {
            driver.close()
        }
    }

    @Test
    fun playlistFiltersSeparateBookmarksFromLocalPlaylists() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            listOf(
                PlaylistEntity(id = "local-bookmarked", name = "Bookmarked local", isLocal = true, bookmarkedAt = now()),
                PlaylistEntity(id = "local-only", name = "Local", isLocal = true),
                PlaylistEntity(id = "remote-bookmarked", name = "Remote", browseId = "PL_remote", bookmarkedAt = now()),
                PlaylistEntity(id = "remote-unsaved", name = "Unsaved", browseId = "PL_unsaved"),
                PlaylistEntity(id = "local-synced", name = "Synced", isLocal = true, browseId = "PL_synced"),
            ).forEach { db.playlistQueries.upsert(it.toDb()) }

            val sections = db.libraryFilterResponse(driver, hideExplicit = false).sections
            fun ids(key: String) = sections.single { it.sourceKey == key }.items.map { it.id }.toSet()
            assertEquals(setOf("local-bookmarked", "PL_remote"), ids("liked-playlists"))
            assertEquals(setOf("local-bookmarked", "local-only"), ids("local-playlists"))
        } finally {
            driver.close()
        }
    }

    @Test
    fun downloadMetadataPreservesLikesAndRejectsUnsafePaths() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.saveSong(item, liked = true)
            assertFailsWith<IllegalArgumentException> { db.markDownload(item, "../outside.m4a") }
            val name = "12345678-1234-1234-1234-123456789abc.m4a"
            db.markDownload(item, name)
            assertEquals(name, db.libraryResponse().downloads.single().downloadPath)
            assertEquals(1L, db.songQueries.selectById(item.id).executeAsOne().liked)
            db.clearDownload(item.id)
            assertTrue(db.libraryResponse().downloads.isEmpty())
            assertEquals(1L, db.songQueries.selectById(item.id).executeAsOne().liked)
        } finally {
            driver.close()
        }
    }

    @Test
    fun playlistEditingPreservesHiddenEntriesAndRejectsInvalidOrder() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.playlistQueries.upsert(PlaylistEntity(id = "LP_edit", name = "Old", isLocal = true).toDb())
            val songs = listOf("first", "hidden", "last").map { id -> item.copy(id = id, title = id) }
            songs.forEachIndexed { index, song ->
                db.saveSong(song)
                db.playlistSongMapQueries.insert("LP_edit", song.id, index.toLong())
            }
            val entries = db.localPlaylistResponse("LP_edit").items
            val first = requireNotNull(entries[0].entryId)
            val last = requireNotNull(entries[2].entryId)
            db.reorderLocalPlaylist(driver, "LP_edit", listOf(last, first))
            assertEquals(listOf("last", "hidden", "first"), db.localPlaylistResponse("LP_edit").items.map { it.id })
            assertFailsWith<IllegalArgumentException> { db.reorderLocalPlaylist(driver, "LP_edit", listOf(last, last)) }
            assertEquals(listOf("last", "hidden", "first"), db.localPlaylistResponse("LP_edit").items.map { it.id })
            db.renameLocalPlaylist("LP_edit", "  Renamed  ")
            assertEquals("Renamed", db.playlistQueries.selectById("LP_edit").executeAsOne().name)
        } finally {
            driver.close()
        }
    }
}
