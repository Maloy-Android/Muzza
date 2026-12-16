@file:OptIn(kotlinx.cinterop.ExperimentalForeignApi::class)

package com.maloy.muzza

import app.cash.sqldelight.driver.native.inMemoryDriver
import com.maloy.muzza.db.Lyrics
import com.maloy.muzza.db.MuzzaDatabase
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class IosLyricsTest {
    @Test
    fun manualLyricsOverrideCachedLyricsAndCanBeRemoved() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.lyricsQueries.upsert(Lyrics("song", lyrics = null, syncedLyrics = "[00:01]Cached"))
            db.saveIosManualLyrics("song", "Manual text", replaceExisting = true)
            assertEquals("Manual text", db.cachedIosLyrics("song"))
            db.saveIosManualLyrics("song", "Older text", replaceExisting = false)
            assertEquals("Manual text", db.cachedIosLyrics("song"))
            db.saveIosManualLyrics("song", "", replaceExisting = true)
            assertEquals("[00:01]Cached", db.cachedIosLyrics("song"))
        } finally {
            driver.close()
        }
    }

    @Test
    fun legacyLyricsImportOnlyWhenManualTextIsAbsent() {
        val driver = inMemoryDriver(MuzzaDatabase.Schema)
        try {
            val db = MuzzaDatabase(driver)
            db.saveIosManualLyrics("song", "Legacy text", replaceExisting = false)
            assertEquals("Legacy text", db.cachedIosLyrics("song"))
            db.saveIosManualLyrics("song", "", replaceExisting = true)
            assertNull(db.cachedIosLyrics("song"))
        } finally {
            driver.close()
        }
    }
}
