package com.maloy.muzza

import com.maloy.innertube.models.SongItem
import com.maloy.innertube.models.Artist
import com.maloy.innertube.models.Album
import com.maloy.innertube.models.BrowseEndpoint
import com.maloy.innertube.models.WatchEndpoint
import com.maloy.innertube.models.MusicResponsiveListItemRenderer
import com.maloy.innertube.models.MusicShelfRenderer
import com.maloy.innertube.models.ResponseContext
import com.maloy.innertube.models.Run
import com.maloy.innertube.models.Runs
import com.maloy.innertube.models.response.BrowseResponse
import com.maloy.innertube.pages.NextResult
import com.maloy.innertube.pages.HomePage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class IosBridgeTest {
    @Test
    fun homeBrowseSectionPreservesHeaderArtwork() {
        val section = HomePage.Section(
            title = "Artist", label = null, thumbnail = "https://example.com/avatar",
            endpoint = BrowseEndpoint("UCartist"),
            items = listOf(SongItem("song", "Song", emptyList(), thumbnail = "")),
            sectionType = HomePage.SectionType.GRID, watchEndpoint = null,
        ).toIosMediaSection(hideExplicit = false)

        assertEquals("https://example.com/avatar", section.moreItem?.thumbnail)
        assertEquals("UCartist", section.moreItem?.id)
    }

    @Test
    fun homeSectionPreservesWatchEndpointAndVisibleInitialSongs() {
        val endpoint = WatchEndpoint(
            videoId = "seed", playlistId = "playlist", playlistSetVideoId = "entry",
            params = "params", index = 3,
        )
        val section = HomePage.Section(
            title = "Home", label = null, thumbnail = null, endpoint = null,
            items = listOf(
                SongItem("visible", "Visible", emptyList(), thumbnail = "", endpoint = endpoint),
                SongItem("hidden", "Hidden", emptyList(), thumbnail = "", explicit = true),
            ),
            sectionType = HomePage.SectionType.GRID, watchEndpoint = endpoint,
        ).toIosMediaSection(hideExplicit = true)

        assertEquals(endpoint.toIosPlayableEndpoint(), section.watchEndpoint)
        assertEquals(listOf("visible"), section.items.map { it.id })
        assertEquals(endpoint.toIosPlayableEndpoint(), section.items.single().radioEndpoint)
        val decoded = iosJson.decodeFromString<IosMediaSection>(iosJson.encodeToString(section))
        assertEquals(section, decoded)
        val withoutEndpoint = iosJson.decodeFromString<IosMediaSection>(
            """{"title":"Old","items":[]}"""
        )
        assertEquals(null, withoutEndpoint.watchEndpoint)
    }

    @Test
    fun libraryContinuationReadsAppendedItemsAndRejectsInvalidPages() {
        val title = MusicResponsiveListItemRenderer.FlexColumn(
            MusicResponsiveListItemRenderer.FlexColumn.MusicResponsiveListItemFlexColumnRenderer(
                text = Runs(listOf(Run("Song", null))), navigationEndpoint = null,
            ),
        )
        val row = MusicResponsiveListItemRenderer(
            badges = null,
            fixedColumns = null,
            flexColumns = listOf(title),
            thumbnail = null,
            menu = null,
            playlistItemData = MusicResponsiveListItemRenderer.PlaylistItemData(null, "song-1"),
            overlay = null,
            navigationEndpoint = null,
        )
        val response = BrowseResponse(
            contents = null,
            continuationContents = null,
            onResponseReceivedActions = listOf(
                BrowseResponse.ResponseAction(
                    BrowseResponse.ResponseAction.ContinuationItems(
                        listOf(MusicShelfRenderer.Content(row, continuationItemRenderer = null)),
                    ),
                ),
            ),
            header = null,
            microformat = null,
            responseContext = ResponseContext(null, null),
            background = null,
        )
        assertEquals(listOf("song-1"), response.toIosLibraryPage("next", hideExplicit = false).items.map { it.id })
        assertFailsWith<IllegalStateException> {
            response.copy(onResponseReceivedActions = null).toIosLibraryPage("next", hideExplicit = false)
        }
    }

    @Test
    fun cancelledRequestsProduceAnExplicitResponse() = runBlocking {
        val response = iosResponse { throw CancellationException() }
        assertEquals("The request was cancelled.", response.error)
    }

    @Test
    fun radioKeepsTheCurrentSongWhenFilteringExplicitTracks() {
        val songs = listOf(
            SongItem("hidden", "Hidden", emptyList(), thumbnail = "", explicit = true),
            SongItem("current", "Current", emptyList(), thumbnail = "", explicit = true),
            SongItem("next", "Next", emptyList(), thumbnail = ""),
        )
        val result = NextResult(
            items = songs,
            currentIndex = 1,
            continuation = "next-page",
            endpoint = WatchEndpoint(videoId = "current"),
        ).toIosRadioResponse(hideExplicit = true)
        assertEquals(listOf("current", "next"), result.items.map { it.id })
        assertEquals(0, result.currentIndex)
        assertTrue(result.radioEndpoint?.videoId == "current")
        assertEquals("next-page", result.continuation)
    }

    @Test
    fun playerMetadataPreservesInnerTubeAlbumAndArtistNavigation() {
        val item = SongItem(
            id = "song",
            title = "Song",
            artists = listOf(Artist(name = "Artist", id = "UCartist")),
            album = Album(name = "Album", id = "MPREalbum"),
            thumbnail = "https://lh3.googleusercontent.com/image=w544-h544-l90-rj",
        ).toIosMediaItem()

        assertEquals("MPREalbum", item.album?.id)
        assertEquals("Album", item.album?.title)
        assertEquals("UCartist", item.artists.single().id)
        assertEquals("Artist", item.artists.single().name)
        assertEquals("https://lh3.googleusercontent.com/image=w1080-h1080-p-l90-rj", item.thumbnail)
    }

    @Test
    fun googleArtworkResizingPreservesQueryParameters() {
        assertEquals(
            "https://yt3.ggpht.com/image=w1080-h1080-p-l90-rj?auth=token",
            "https://yt3.ggpht.com/image=s544-c-k-c0x00ffffff-no-rj?auth=token".toIosArtworkUrl(),
        )
    }
}
