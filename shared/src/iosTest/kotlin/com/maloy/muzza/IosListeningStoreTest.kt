@file:OptIn(kotlinx.cinterop.ExperimentalForeignApi::class)

package com.maloy.muzza

import app.cash.sqldelight.driver.native.inMemoryDriver
import co.touchlab.sqliter.DatabaseFileContext
import co.touchlab.sqliter.databaseFileExists
import com.maloy.muzza.data.db.createIosDatabaseDriver
import com.maloy.muzza.db.MuzzaDatabase
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import platform.Foundation.NSUUID
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFails
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class IosListeningStoreTest {
    private val song = IosMediaItem(
        id = "song-1",
        title = "Song",
        subtitle = "Artist",
        thumbnail = "cover",
        kind = "song",
        album = IosAlbumMetadata("album-1", "Album"),
        artists = listOf(IosArtistMetadata("artist-1", "Artist")),
    )
    private val local = IosMediaItem("local:one", "Local", "Local", "", "song")

    @Test
    fun legacyStatsSurviveReopeningWithoutGuessingWhichHistoryRowsMatch() {
        val name = "muzza-listening-test-${NSUUID().UUIDString}.db"
        val legacy = """
            [
              {"item":{"id":"song-1","title":"Song","subtitle":"Artist","thumbnail":"cover",
                       "kind":"song","artists":[{"name":"Guest"}],
                       "album":{"id":"album-1","title":"Album"}},
               "playlistID":"playlist-1","playedAt":42.25},
              {"item":{"id":"song-1","title":"Song","subtitle":"Artist","thumbnail":"cover",
                       "kind":"song","artists":[{"name":"Guest"}],
                       "album":{"id":"album-1","title":"Album"}},
               "playlistID":"playlist-1","playedAt":42.25},
              {"item":{"id":"local:one","title":"Local","subtitle":"Local","thumbnail":"","kind":"song"},
               "playedAt":43}
            ]
        """.trimIndent()
        try {
            val first = createIosDatabaseDriver(name)
            try {
                val db = MuzzaDatabase(first)
                val store = IosListeningStore(first)
                db.saveSong(song)
                db.eventQueries.insert(song.id, "2001-01-01T00:00:42", 0)
                db.migrateIosListeningHistory(store, legacy, """{"song-1":978307242.25,"older":12}""")

                val stats = store.statistics(null)
                assertEquals(2L, stats.tracks.single { it.item.id == song.id }.count)
                assertEquals(1L, stats.tracks.single { it.item.id == local.id }.count)
                assertEquals(2L, stats.artists.single().count)
                assertEquals(null, stats.artists.single().artist.id)
                assertEquals(mapOf("playlist-1" to 2L), stats.playlists)
                assertEquals(1, db.eventQueries.selectRecent(100).executeAsList().size)
                assertEquals(2L, store.statistics(42.25).tracks.single { it.item.id == song.id }.count)
                assertEquals(1, store.statistics(42.26).tracks.size)
                assertEquals(mapOf("song-1" to 978_307_242.25, "older" to 12.0), store.recentPlayedAt())
            } finally {
                first.close()
            }

            val second = createIosDatabaseDriver(name)
            try {
                val db = MuzzaDatabase(second)
                val store = IosListeningStore(second)
                db.migrateIosListeningHistory(store, "not json", "not json")
                assertEquals(2L, store.statistics(null).tracks.single { it.item.id == song.id }.count)
                assertEquals(1, db.eventQueries.selectRecent(100).executeAsList().size)

                val play = IosListeningPlay("new-play", local, "playlist-1", 721_692_800.5)
                db.recordIosListeningPlay(store, play)
                db.recordIosListeningPlay(store, play)
                assertEquals(2L, store.statistics(null).tracks.single { it.item.id == local.id }.count)
                assertEquals(2, db.eventQueries.selectRecent(100).executeAsList().size)
                assertEquals(1L, db.songQueries.selectById(local.id).executeAsOne().isLocal)
                assertEquals(1_700_000_000.5, store.recentPlayedAt()[local.id])
                assertFailsWith<IllegalStateException> {
                    db.recordIosListeningPlay(store, play.copy(playlistID = "different"))
                }
                assertEquals(2, db.eventQueries.selectRecent(100).executeAsList().size)
            } finally {
                second.close()
            }
        } finally {
            DatabaseFileContext.deleteDatabase(name)
            assertFalse(DatabaseFileContext.databaseFileExists(name))
        }
    }

    @Test
    fun failedMigrationRollsBackAndLaterImportDoesNotOverwriteNewPlays() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosListeningStore(driver)
            val legacyEvent = IosLegacyListeningEvent(song, "playlist-1", 100.0)
            val legacy = iosJson.encodeToString(listOf(legacyEvent))
            assertFailsWith<SerializationException> {
                db.migrateIosListeningHistory(store, legacy, "invalid")
            }
            assertFalse(store.legacyMigrated())
            assertTrue(store.statistics(null).tracks.isEmpty())

            assertFailsWith<IllegalStateException> {
                db.transaction {
                    store.insertLegacy(0, legacyEvent)
                    store.markLegacyMigrated()
                    error("interrupted")
                }
            }
            assertFalse(store.legacyMigrated())
            assertTrue(store.statistics(null).tracks.isEmpty())

            db.recordIosListeningPlay(store, IosListeningPlay("live", song.copy(title = "New"), null, 2_000.0))
            db.migrateIosListeningHistory(store, legacy, """{"song-1":1,"old-song":2}""")
            assertTrue(store.legacyMigrated())
            assertEquals(978_309_200.0, store.recentPlayedAt()[song.id])
            assertEquals(2.0, store.recentPlayedAt()["old-song"])
            val stats = store.statistics(null)
            assertEquals(2L, stats.tracks.single().count)
            assertEquals("Song", stats.tracks.single().item.title)
        } finally {
            driver.close()
        }
    }

    @Test
    fun aggregationRespectsInclusivePeriodsCreditsAlbumsAndPlaylists() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosListeningStore(driver)
            val withGuest = song.copy(
                title = "New title",
                artists = listOf(
                    IosArtistMetadata("artist-1", "Artist", thumbnail = "artist-cover"),
                    IosArtistMetadata(name = "Guest"),
                ),
            )
            db.recordIosListeningPlay(store, IosListeningPlay("old", song, "playlist-1", 100.0))
            db.recordIosListeningPlay(store, IosListeningPlay("boundary", withGuest, "playlist-1", 200.0))
            db.recordIosListeningPlay(
                store,
                IosListeningPlay("new", withGuest.copy(id = "song-2", title = "Other"), "playlist-2", 300.0),
            )
            db.recordIosListeningPlay(store, IosListeningPlay("local", local, null, 400.0))

            val all = store.statistics(null)
            assertEquals(2L, all.tracks.single { it.item.id == song.id }.count)
            assertEquals("Song", all.tracks.single { it.item.id == song.id }.item.title)
            assertEquals(3L, all.albums.single().count)
            val artist = all.artists.single { it.artist.id == "artist-1" }
            assertEquals(3L, artist.count)
            assertEquals("artist-cover", artist.fallbackThumbnail)
            assertEquals(2L, all.artists.single { it.artist.name == "Guest" }.count)
            assertEquals(mapOf("playlist-1" to 2L, "playlist-2" to 1L), all.playlists)

            val period = store.statistics(200.0)
            assertEquals(1L, period.tracks.single { it.item.id == song.id }.count)
            assertEquals("New title", period.tracks.single { it.item.id == song.id }.item.title)
            assertEquals(2L, period.albums.single().count)
            assertEquals(2L, period.artists.single { it.artist.id == "artist-1" }.count)
            assertEquals(mapOf("playlist-1" to 1L, "playlist-2" to 1L), period.playlists)
            assertTrue(store.statistics(401.0).tracks.isEmpty())
        } finally {
            driver.close()
        }
    }

    @Test
    fun allFifthPlaceTiesRemainAvailableForLocalizedRanking() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosListeningStore(driver)
            repeat(6) { index ->
                val item = song.copy(id = "song-$index", title = "Title $index")
                repeat(2) { play ->
                    db.recordIosListeningPlay(
                        store, IosListeningPlay("event-$index-$play", item, null, 1_000.0 + play),
                    )
                }
            }
            db.recordIosListeningPlay(store, IosListeningPlay("less", local, null, 2_000.0))
            val tracks = store.statistics(null).tracks
            assertEquals(6, tracks.size)
            assertTrue(tracks.all { it.count == 2L })
            assertTrue(tracks.none { it.item.id == local.id })
        } finally {
            driver.close()
        }
    }

    @Test
    fun failedPlayRollsBackHistoryAndCanBeRetriedWithTheSameId() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosListeningStore(driver)
            val play = IosListeningPlay("retry", song, "playlist-1", 1_000.0)
            driver.execute(
                null,
                """
                CREATE TRIGGER fail_listening_artist BEFORE INSERT ON iosListeningArtist
                BEGIN SELECT RAISE(ABORT, 'test failure'); END
                """.trimIndent(),
                0,
            ).value
            assertFails { db.recordIosListeningPlay(store, play) }
            assertTrue(db.eventQueries.selectRecent(100).executeAsList().isEmpty())
            assertTrue(store.statistics(null).tracks.isEmpty())
            assertTrue(store.recentPlayedAt().isEmpty())
            assertEquals(null, db.songQueries.selectById(song.id).executeAsOneOrNull())

            driver.execute(null, "DROP TRIGGER fail_listening_artist", 0).value
            db.recordIosListeningPlay(store, play)
            db.recordIosListeningPlay(store, play)
            assertEquals(1, db.eventQueries.selectRecent(100).executeAsList().size)
            assertEquals(1L, store.statistics(null).tracks.single().count)
        } finally {
            driver.close()
        }
    }

    @Test
    fun localPlayWithMissingTitleKeepsItsStatisticsSnapshot() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosListeningStore(driver)
            val untitled = local.copy(title = "")
            db.recordIosListeningPlay(store, IosListeningPlay("untitled", untitled, null, 1_000.0))
            assertEquals("", store.statistics(null).tracks.single().item.title)
            assertEquals(local.id, db.songQueries.selectById(local.id).executeAsOne().title)
            assertEquals(1L, db.songQueries.selectById(local.id).executeAsOne().isLocal)
        } finally {
            driver.close()
        }
    }

    @Test
    fun localSongsDoNotConsumeRemoteRecommendationLimit() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosListeningStore(driver)
            repeat(3) { index ->
                db.recordIosListeningPlay(
                    store, IosListeningPlay("local-$index", local, null, 1_000.0 + index),
                )
            }
            db.recordIosListeningPlay(store, IosListeningPlay("remote", song, null, 2_000.0))
            assertEquals(listOf(song.id), store.topRemoteSongIds(1))
        } finally {
            driver.close()
        }
    }

    @Test
    fun clearingIsAtomicAndPreventsLegacyReimport() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosListeningStore(driver)
            val legacy = iosJson.encodeToString(listOf(IosLegacyListeningEvent(song, "playlist-1", 1.0)))
            db.migrateIosListeningHistory(store, legacy, """{"song-1":1}""")
            db.recordIosListeningPlay(store, IosListeningPlay("live", song, "playlist-1", 2_000.0))

            assertFailsWith<IllegalStateException> {
                db.transaction {
                    db.eventQueries.clearAll()
                    store.clear()
                    error("interrupted")
                }
            }
            assertEquals(1, db.eventQueries.selectRecent(100).executeAsList().size)
            assertEquals(2L, store.statistics(null).tracks.single().count)

            db.clearIosListeningHistory(store)
            assertTrue(db.eventQueries.selectRecent(100).executeAsList().isEmpty())
            assertTrue(store.statistics(null).tracks.isEmpty())
            assertTrue(store.statistics(null).artists.isEmpty())
            assertTrue(store.statistics(null).playlists.isEmpty())
            assertTrue(store.recentPlayedAt().isEmpty())
            assertTrue(store.legacyMigrated())
            db.migrateIosListeningHistory(store, legacy, """{"song-1":1}""")
            assertTrue(store.statistics(null).tracks.isEmpty())
        } finally {
            driver.close()
        }
    }

    @Test
    fun clearingBeforeMigrationPreventsAnInFlightImportFromRestoringOldPlays() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            val store = IosListeningStore(driver)
            val legacy = iosJson.encodeToString(listOf(IosLegacyListeningEvent(song, null, 1.0)))
            db.clearIosListeningHistory(store)
            db.migrateIosListeningHistory(store, legacy, """{"song-1":1}""")
            assertTrue(store.legacyMigrated())
            assertTrue(store.statistics(null).tracks.isEmpty())
            assertTrue(store.recentPlayedAt().isEmpty())
        } finally {
            driver.close()
        }
    }
}
