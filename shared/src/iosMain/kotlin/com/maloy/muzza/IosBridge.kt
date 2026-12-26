package com.maloy.muzza

import com.maloy.innertube.YouTube
import com.maloy.innertube.models.AlbumItem
import com.maloy.innertube.models.Artist
import com.maloy.innertube.models.ArtistItem
import com.maloy.innertube.models.BrowseEndpoint
import com.maloy.innertube.models.GridRenderer
import com.maloy.innertube.models.MusicNavigationButtonRenderer
import com.maloy.innertube.models.NavigationEndpoint
import com.maloy.innertube.models.MusicResponsiveListItemRenderer
import com.maloy.innertube.models.MusicTwoRowItemRenderer
import com.maloy.innertube.models.PlaylistItem
import com.maloy.innertube.models.SectionListRenderer
import com.maloy.innertube.models.SongItem
import com.maloy.innertube.models.WatchEndpoint
import com.maloy.innertube.models.YTItem
import com.maloy.innertube.models.getContinuation
import com.maloy.innertube.models.oddElements
import com.maloy.innertube.models.splitBySeparator
import com.maloy.innertube.models.WatchEndpoint.WatchEndpointMusicSupportedConfigs.WatchEndpointMusicConfig.Companion.MUSIC_VIDEO_TYPE_ATV
import com.maloy.innertube.pages.ArtistItemsPage
import com.maloy.innertube.pages.HomePage
import com.maloy.innertube.pages.NextResult
import com.maloy.innertube.models.response.BrowseResponse
import com.metrolist.innertubex.models.YouTubeClient.Companion.WEB_REMIX
import com.metrolist.innertubex.models.YouTubeLocale
import io.ktor.client.call.body
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlin.time.Clock

@Serializable
data class IosArtistMetadata(
    val id: String? = null,
    val name: String,
    val thumbnail: String? = null,
    val isProfile: Boolean = false,
)

@Serializable
data class IosAlbumMetadata(
    val id: String,
    val title: String,
    val thumbnail: String? = null,
    val year: Int? = null,
    val releaseDate: String? = null,
    val artists: List<IosArtistMetadata> = emptyList(),
)

@Serializable
data class IosPlayableRadioEndpoint(
    val videoId: String? = null,
    val playlistId: String? = null,
    val playlistSetVideoId: String? = null,
    val params: String? = null,
    val index: Int? = null,
)

@Serializable
data class IosMediaItem(
    val id: String,
    val title: String,
    val subtitle: String,
    val thumbnail: String,
    val kind: String,
    val params: String? = null,
    val explicit: Boolean = false,
    val duration: Int? = null,
    val entryId: Long? = null,
    val downloadPath: String? = null,
    val remoteLiked: Boolean? = null,
    val artists: List<IosArtistMetadata> = emptyList(),
    val album: IosAlbumMetadata? = null,
    val playlistId: String? = null,
    val playlistTitle: String? = null,
    val isEditable: Boolean = false,
    val isVideoSong: Boolean = false,
    val stripeColor: Long? = null,
    val radioEndpoint: IosPlayableRadioEndpoint? = null,
    val year: Int? = null,
    val releaseDate: String? = null,
    val description: String? = null,
    val songCountText: String? = null,
    val authorAvatarUrl: String? = null,
    val subscriberCountText: String? = null,
    val monthlyListenerCount: String? = null,
    val banner: String? = null,
    val playedAt: String? = null,
)

@Serializable
data class IosMediaSection(
    val title: String,
    val items: List<IosMediaItem>,
    val moreItem: IosMediaItem? = null,
    val sourceKey: String? = null,
    val watchEndpoint: IosPlayableRadioEndpoint? = null,
)

@Serializable
data class IosHomeChip(
    val title: String,
    val params: String,
)

@Serializable
data class IosAccountProfile(
    val name: String,
    val email: String? = null,
    val channelHandle: String? = null,
    val thumbnailUrl: String? = null,
)

@Serializable
data class IosBridgeResponse(
    val sections: List<IosMediaSection> = emptyList(),
    val items: List<IosMediaItem> = emptyList(),
    val collection: IosMediaItem? = null,
    val playlists: List<IosMediaItem> = emptyList(),
    val albums: List<IosMediaItem> = emptyList(),
    val artists: List<IosMediaItem> = emptyList(),
    val downloads: List<IosMediaItem> = emptyList(),
    val librarySongs: List<IosMediaItem>? = null,
    val recent: List<IosMediaItem> = emptyList(),
    val chips: List<IosHomeChip> = emptyList(),
    val continuation: String? = null,
    val relatedContinuation: String? = null,
    val audioUrl: String? = null,
    val headers: Map<String, String> = emptyMap(),
    val contentLength: Long? = null,
    val lyrics: String? = null,
    val account: IosAccountProfile? = null,
    val radioEndpoint: WatchEndpoint? = null,
    val loudnessDb: Double? = null,
    val perceptualLoudnessDb: Double? = null,
    val currentIndex: Int? = null,
    val errorCode: String? = null,
    val error: String? = null,
    val cachedAt: Long? = null,
    val hydratedCount: Int = 0,
    val listeningStatistics: IosListeningStatistics? = null,
    val recentPlayedAt: Map<String, Double>? = null,
    val suggestionsError: String? = null,
)

private val iosBridgeScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
private val iosVisitorMutex = Mutex()
internal val iosJson = Json {
    encodeDefaults = true
    ignoreUnknownKeys = true
}

private var iosGl = "US"
private var iosHl = "en"
internal var iosCollectionScope = "anonymous"

internal fun iosCollectionKey(kind: String, id: String, params: String?): IosCollectionKey =
    IosCollectionKey(
        iosCollectionScope,
        "$iosGl:$iosHl",
        kind,
        if (kind == "playlist") id.removePrefix("VL") else id,
        params.orEmpty(),
    )

fun configureIosLocale(gl: String, hl: String) {
    iosGl = gl.takeIf(String::isNotBlank) ?: "US"
    iosHl = hl.takeIf(String::isNotBlank) ?: "en"
    YouTube.locale = YouTubeLocale(gl = iosGl, hl = iosHl)
}

internal fun iosRequest(
    completion: (String) -> Unit,
    initializeVisitor: Boolean = true,
    retryWithVisitor: Boolean = initializeVisitor,
    block: suspend () -> IosBridgeResponse,
) {
    iosBridgeScope.launch {
        YouTube.locale = YouTubeLocale(gl = iosGl, hl = iosHl)
        if (initializeVisitor) ensureIosVisitorData()
        completion(iosJson.encodeToString(iosRequestResponse(block, retryWithVisitor)))
    }
}

internal suspend fun ensureIosVisitorData() {
    if (!YouTube.visitorData.isNullOrBlank()) return
    iosVisitorMutex.withLock {
        if (YouTube.visitorData.isNullOrBlank()) {
            YouTube.visitorData = YouTube.visitorData().getOrNull() ?: YouTube.DEFAULT_VISITOR_DATA
        }
    }
}

internal fun iosLocalRequest(completion: (String) -> Unit, block: suspend () -> IosBridgeResponse) =
    iosRequest(completion, initializeVisitor = false, block = block)

internal suspend fun iosResponse(block: suspend () -> IosBridgeResponse): IosBridgeResponse =
    iosRequestResponse(block, retryWithVisitor = true)

private suspend fun iosRequestResponse(
    block: suspend () -> IosBridgeResponse,
    retryWithVisitor: Boolean,
): IosBridgeResponse =
    try {
        block()
    } catch (error: CancellationException) {
        IosBridgeResponse(error = "The request was cancelled.")
    } catch (error: Exception) {
        val message = error.message.orEmpty()
        if (retryWithVisitor && ("400" in message || "INVALID_ARGUMENT" in message || "badRequest" in message)) {
            YouTube.visitorData = YouTube.visitorData().getOrNull()
                ?.takeIf(String::isNotBlank)
                ?: YouTube.DEFAULT_VISITOR_DATA
            try {
                return block()
            } catch (retryError: CancellationException) {
                return IosBridgeResponse(error = "The request was cancelled.")
            } catch (retryError: Exception) {
                return iosResponseFromError(retryError)
            }
        }
        iosResponseFromError(error)
    }

private fun iosResponseFromError(error: Exception): IosBridgeResponse =
    IosBridgeResponse(
        errorCode = if (error is IosDuplicateSongException) "duplicate_song" else null,
        error = error.message?.takeIf(String::isNotBlank) ?: error::class.simpleName ?: "Unknown error",
    )

internal fun YTItem.toIosMediaItem(): IosMediaItem {
    val subtitle = when (this) {
        is SongItem -> artists.joinToString { it.name }.ifBlank { "Song" }
        is AlbumItem -> artists?.joinToString { it.name }.orEmpty().ifBlank { "Album" }
        is PlaylistItem -> author?.name?.ifBlank { "Playlist" } ?: "Playlist"
        is ArtistItem -> subscriptions?.ifBlank { "Artist" } ?: "Artist"
    }
    val kind = when (this) {
        is SongItem -> "song"
        is AlbumItem -> "album"
        is PlaylistItem -> "playlist"
        is ArtistItem -> "artist"
    }
    val song = this as? SongItem
    val album = this as? AlbumItem
    val playlist = this as? PlaylistItem
    return IosMediaItem(
        id = id,
        title = title,
        subtitle = subtitle,
        thumbnail = thumbnail.toIosArtworkUrl(),
        kind = kind,
        explicit = explicit,
        duration = song?.duration,
        artists = when (this) {
            is SongItem -> artists.map { it.toIosArtistMetadata() }
            is AlbumItem -> artists.orEmpty().map { it.toIosArtistMetadata() }
            is PlaylistItem -> listOfNotNull(author?.toIosArtistMetadata())
            is ArtistItem -> listOf(IosArtistMetadata(id, title, thumbnail.toIosArtworkUrl(), isProfile))
        },
        album = song?.album?.let { IosAlbumMetadata(it.id, it.name) }
            ?: album?.let {
                IosAlbumMetadata(
                    id = it.id,
                    title = it.title,
                    thumbnail = it.thumbnail.toIosArtworkUrl(),
                    year = it.year,
                    releaseDate = it.releaseDate,
                    artists = it.artists.orEmpty().map { artist -> artist.toIosArtistMetadata() },
                )
            },
        playlistId = when (this) {
            is AlbumItem -> playlistId
            is PlaylistItem -> id
            else -> null
        },
        playlistTitle = (this as? PlaylistItem)?.title,
        isEditable = (this as? PlaylistItem)?.isEditable ?: false,
        isVideoSong = song?.isVideoSong ?: false,
        radioEndpoint = when (this) {
            is SongItem -> endpoint?.toIosPlayableEndpoint()
            is AlbumItem -> radioEndpoint?.toIosPlayableEndpoint()
            is PlaylistItem -> radioEndpoint?.toIosPlayableEndpoint()
            is ArtistItem -> radioEndpoint?.toIosPlayableEndpoint()
            else -> null
        },
        year = album?.year,
        releaseDate = album?.releaseDate,
        description = playlist?.description,
        songCountText = playlist?.songCountText,
        authorAvatarUrl = playlist?.authorAvatarUrl?.toIosArtworkUrl(),
    )
}

internal fun WatchEndpoint.toIosPlayableEndpoint() = IosPlayableRadioEndpoint(
    videoId = videoId,
    playlistId = playlistId,
    playlistSetVideoId = playlistSetVideoId,
    params = params,
    index = index,
)

private fun com.maloy.innertube.models.Artist.toIosArtistMetadata() =
    IosArtistMetadata(id = id, name = name, isProfile = isProfile)

private val iosGoogleArtworkSize =
    Regex("^(https://(?:lh3|yt3)\\.googleusercontent\\.com/[^?]*?)=w(\\d+)-h(\\d+)[^?]*(\\?.*)?$")
private val iosGgphtArtworkSize =
    Regex("^(https://yt3\\.ggpht\\.com/[^?=]+)=(?:s(\\d+)|w(\\d+)-h(\\d+))[^?]*(\\?.*)?$")

internal fun String.toIosArtworkUrl(): String {
    iosGoogleArtworkSize.matchEntire(this)?.groupValues?.let {
        val originalWidth = it[2].toLongOrNull() ?: return this
        val originalHeight = it[3].toLongOrNull() ?: return this
        if (originalWidth == 0L) return this
        val targetHeight = (1080L * originalHeight / originalWidth).coerceAtLeast(1)
        return "${it[1]}=w1080-h$targetHeight-p-l90-rj${it[4]}"
    }
    iosGgphtArtworkSize.matchEntire(this)?.groupValues?.let {
        val width = it[3].toLongOrNull() ?: return "${it[1]}=w1080-h1080-p-l90-rj${it[5]}"
        val height = it[4].toLongOrNull() ?: return this
        if (width == 0L) return this
        val targetHeight = (1080L * height / width).coerceAtLeast(1)
        return "${it[1]}=w1080-h$targetHeight-p-l90-rj${it[5]}"
    }
    return this
}

internal fun List<YTItem>.iosItems(hideExplicit: Boolean): List<IosMediaItem> =
    asSequence()
        .filter { !hideExplicit || !it.explicit }
        .map(YTItem::toIosMediaItem)
        .toList()

private fun BrowseEndpoint.toIosBrowseItem(title: String, kind: String? = null): IosMediaItem =
    IosMediaItem(
        id = browseId,
        title = title,
        subtitle = "",
        thumbnail = "",
        kind = kind ?: when {
            isArtistEndpoint || isProfile -> "artist"
            isAlbumEndpoint -> "album"
            isPlaylistEndpoint -> "playlist"
            else -> "browse"
        },
        params = params,
    )

private fun BrowseEndpoint.sectionIdentityKey(): String =
    "browse:$browseId:${params.orEmpty()}"

private fun WatchEndpoint.sectionIdentityKey(): String =
    "watch:${videoId.orEmpty()}:${playlistId.orEmpty()}:${playlistSetVideoId.orEmpty()}:${params.orEmpty()}:${index ?: ""}"

internal fun HomePage.Section.toIosMediaSection(hideExplicit: Boolean): IosMediaSection {
    val sourceKey = endpoint?.sectionIdentityKey()
        ?: watchEndpoint?.sectionIdentityKey()
        ?: "home:$title:${label.orEmpty()}:${thumbnail.orEmpty()}:${sectionType.name}"
    return IosMediaSection(
        title = title,
        items = items.iosItems(hideExplicit),
        moreItem = endpoint?.toIosBrowseItem(title),
        sourceKey = sourceKey,
        watchEndpoint = watchEndpoint?.toIosPlayableEndpoint(),
    )
}

private fun MusicNavigationButtonRenderer.toIosGenreItemOrNull(): IosMediaItem? {
    val title = buttonText.runs?.firstOrNull()?.text ?: return null
    val endpoint = clickCommand.browseEndpoint ?: return null
    return IosMediaItem(
        id = endpoint.browseId,
        title = title,
        subtitle = "",
        thumbnail = "",
        kind = "genre",
        params = endpoint.params,
        stripeColor = solid?.leftStripeColor,
    )
}

private suspend fun fetchIosMoodAndGenresSections(): List<IosMediaSection> {
    val response = YouTube.extractionTransport().innerTube
        .browse(WEB_REMIX, browseId = "FEmusic_moods_and_genres")
        .body<BrowseResponse>()
    val contents = response.contents?.singleColumnBrowseResultsRenderer?.tabs?.firstOrNull()
        ?.tabRenderer?.content?.sectionListRenderer?.contents.orEmpty()
    return contents.mapNotNull { content ->
        val grid = content.gridRenderer ?: return@mapNotNull null
        val title = grid.header?.gridHeaderRenderer?.title?.runs?.firstOrNull()?.text
            ?: return@mapNotNull null
        val items = grid.items.mapNotNull { it.musicNavigationButtonRenderer?.toIosGenreItemOrNull() }
            .distinctBy { it.id to it.params }
        items.takeIf { it.isNotEmpty() }?.let { IosMediaSection(title, it) }
    }
}

private fun MusicTwoRowItemRenderer.toIosMediaItemOrNull(): IosMediaItem? {
    ArtistItemsPage.fromMusicTwoRowItemRenderer(this)?.let { return it.toIosMediaItem() }

    val browseId = navigationEndpoint.browseEndpoint?.browseId
    val videoId = navigationEndpoint.watchEndpoint?.videoId
    val kind = when {
        isSong -> "song"
        isAlbum -> "album"
        isPlaylist -> "playlist"
        isArtist || isUserChannel -> "artist"
        else -> return null
    }
    val id = when (kind) {
        "song" -> videoId
        "playlist" -> browseId?.removePrefix("VL")
        else -> browseId
    }?.takeIf(String::isNotBlank) ?: return null
    val title = title.runs?.firstOrNull()?.text?.takeIf(String::isNotBlank) ?: return null
    val subtitleSegments = subtitle?.runs.orEmpty().splitBySeparator()
    val artistRuns = when (kind) {
        "album" -> subtitleSegments.getOrNull(1)?.oddElements().orEmpty()
        "playlist" -> subtitleSegments.getOrNull(1)?.oddElements().orEmpty()
        else -> subtitle?.runs.orEmpty().oddElements()
    }
    val artists = artistRuns.mapNotNull { run ->
        val name = run.text.takeIf(String::isNotBlank) ?: return@mapNotNull null
        IosArtistMetadata(
            id = run.navigationEndpoint?.browseEndpoint?.browseId,
            name = name,
        )
    }.ifEmpty {
        subtitle?.runs.orEmpty().mapNotNull { run ->
            val name = run.text.takeIf(String::isNotBlank) ?: return@mapNotNull null
            run.navigationEndpoint?.browseEndpoint?.browseId?.takeIf(String::isNotBlank)?.let {
                IosArtistMetadata(it, name)
            }
        }
    }
    val menuAlbum = if (kind == "song") {
        menu?.menuRenderer?.items?.mapNotNull { it.menuNavigationItemRenderer }
            ?.firstOrNull {
                it.navigationEndpoint.browseEndpoint?.browseId?.startsWith("MPREb_") == true
            }?.let {
                val endpoint = it.navigationEndpoint.browseEndpoint ?: return@let null
                IosAlbumMetadata(endpoint.browseId, it.text.runs?.firstOrNull()?.text.orEmpty())
            }
    } else {
        null
    }
    return IosMediaItem(
        id = id,
        title = title,
        subtitle = subtitle?.runs?.joinToString("") { it.text }.orEmpty(),
        thumbnail = thumbnailRenderer.musicThumbnailRenderer?.getThumbnailUrl().orEmpty().toIosArtworkUrl(),
        kind = kind,
        explicit = subtitleBadges?.any {
            it.musicInlineBadgeRenderer?.icon?.iconType == "MUSIC_EXPLICIT_BADGE"
        } == true,
        artists = artists,
        album = when {
            kind == "album" -> IosAlbumMetadata(id, title)
            else -> menuAlbum
        },
        playlistId = if (kind == "playlist") id else null,
        playlistTitle = if (kind == "playlist") title else null,
        isVideoSong = kind == "song" && musicVideoType != null && musicVideoType != MUSIC_VIDEO_TYPE_ATV,
    )
}

private fun MusicResponsiveListItemRenderer.toIosMediaItemOrNull(): IosMediaItem? {
    ArtistItemsPage.fromMusicResponsiveListItemRenderer(this)?.let { return it.toIosMediaItem() }
    val titleColumn = flexColumns.firstOrNull()?.musicResponsiveListItemFlexColumnRenderer?.text
    val titleRun = titleColumn?.runs?.firstOrNull()
    val browseEndpoint = navigationEndpoint?.browseEndpoint ?: titleRun?.navigationEndpoint?.browseEndpoint
    val videoId = playlistItemData?.videoId
        ?: navigationEndpoint?.watchEndpoint?.videoId
        ?: titleRun?.navigationEndpoint?.watchEndpoint?.videoId
    val kind = when {
        isSong -> "song"
        isPlaylist -> "playlist"
        isAlbum -> "album"
        isArtist || isUserChannel -> "artist"
        else -> return null
    }
    val id = when (kind) {
        "song" -> videoId
        "playlist" -> browseEndpoint?.browseId?.removePrefix("VL")
        else -> browseEndpoint?.browseId
    }
    if (id.isNullOrBlank()) return null
    val title = titleRun?.text?.takeIf(String::isNotBlank) ?: return null
    val secondaryRuns = flexColumns.getOrNull(1)
        ?.musicResponsiveListItemFlexColumnRenderer
        ?.text
        ?.runs
        ?.splitBySeparator()
        .orEmpty()
    val artistRuns = when (kind) {
        "song" -> secondaryRuns.firstOrNull()?.oddElements().orEmpty()
        "album" -> secondaryRuns.getOrNull(1)?.oddElements()
            ?.takeIf { it.isNotEmpty() }
            ?: secondaryRuns.firstOrNull()?.oddElements().orEmpty()
        "playlist" -> secondaryRuns.firstOrNull()?.oddElements().orEmpty()
        else -> secondaryRuns.firstOrNull()?.oddElements().orEmpty()
    }
    val artists = artistRuns.joinToString("") { it.text }
    val artistMetadata = artistRuns.mapNotNull { run ->
        val name = run.text.takeIf(String::isNotBlank) ?: return@mapNotNull null
        IosArtistMetadata(
            id = run.navigationEndpoint?.browseEndpoint?.browseId,
            name = name,
        )
    }.ifEmpty {
        flexColumns.getOrNull(1)
            ?.musicResponsiveListItemFlexColumnRenderer
            ?.text
            ?.runs
            ?.mapNotNull { run ->
                val name = run.text.takeIf(String::isNotBlank) ?: return@mapNotNull null
                run.navigationEndpoint?.browseEndpoint?.browseId
                    ?.takeIf(String::isNotBlank)
                    ?.let { IosArtistMetadata(it, name) }
            }
            .orEmpty()
    }
    val albumRun = flexColumns.getOrNull(2)
        ?.musicResponsiveListItemFlexColumnRenderer
        ?.text
        ?.runs
        ?.firstOrNull()
    val menuAlbum = if (kind == "song") {
        menu?.menuRenderer?.items?.mapNotNull { it.menuNavigationItemRenderer }
            ?.firstOrNull {
                it.navigationEndpoint.browseEndpoint?.browseId?.startsWith("MPREb_") == true
            }?.let {
                val endpoint = it.navigationEndpoint.browseEndpoint ?: return@let null
                IosAlbumMetadata(endpoint.browseId, it.text.runs?.firstOrNull()?.text.orEmpty())
            }
    } else {
        null
    }
    return IosMediaItem(
        id = id,
        title = title,
        subtitle = artists.ifBlank { if (kind == "song") "Song" else kind.replaceFirstChar(Char::uppercase) },
        thumbnail = thumbnail?.musicThumbnailRenderer?.getThumbnailUrl().orEmpty().toIosArtworkUrl(),
        kind = kind,
        explicit = badges?.any {
            it.musicInlineBadgeRenderer?.icon?.iconType == "MUSIC_EXPLICIT_BADGE"
        } == true,
        artists = artistMetadata,
        album = menuAlbum ?: albumRun?.navigationEndpoint?.browseEndpoint?.browseId?.let { albumId ->
            IosAlbumMetadata(albumId, albumRun.text)
        },
        isVideoSong = kind == "song" && musicVideoType != null && musicVideoType != MUSIC_VIDEO_TYPE_ATV,
    )
}

private fun SectionListRenderer.Content.toIosMediaSection(
    hideExplicit: Boolean,
    fallbackTitle: String? = null,
): IosMediaSection? {
    val title: String
    val items: List<IosMediaItem>
    val endpoint: BrowseEndpoint?
    var sourceKey: String? = null
    when {
        musicCarouselShelfRenderer != null -> {
            val renderer = musicCarouselShelfRenderer ?: return null
            val header = renderer.header?.musicCarouselShelfBasicHeaderRenderer ?: return null
            val titleRuns = header.title.runs.orEmpty()
            val titleRun = titleRuns.firstOrNull()
            title = titleRun?.text ?: return null
            val moreEndpoint = header.moreContentButton?.buttonRenderer?.navigationEndpoint
            endpoint = titleRuns.firstNotNullOfOrNull {
                it.navigationEndpoint?.browseEndpoint
            } ?: moreEndpoint?.browseEndpoint
            val thumbnail = header.thumbnail?.musicThumbnailRenderer?.getThumbnailUrl()
            val strapline = header.strapline?.runs?.firstOrNull()?.text
            sourceKey = endpoint?.sectionIdentityKey()
                ?: titleRun?.navigationEndpoint?.anyWatchEndpoint?.sectionIdentityKey()
                ?: moreEndpoint?.browseEndpoint?.sectionIdentityKey()
                ?: if (thumbnail != null || strapline != null) {
                    "renderer:carousel:$title:${strapline.orEmpty()}:$thumbnail"
                } else {
                    null
                }
            items = renderer.contents.mapNotNull { content ->
                content.musicTwoRowItemRenderer?.toIosMediaItemOrNull()
                    ?: content.musicResponsiveListItemRenderer?.toIosMediaItemOrNull()
            }
        }
        musicShelfRenderer != null -> {
            val renderer = musicShelfRenderer ?: return null
            val titleRun = renderer.title?.runs?.firstOrNull()
            val moreEndpoint = renderer.moreContentButton?.buttonRenderer?.navigationEndpoint
            title = renderer.title?.runs?.firstOrNull()?.text
                ?: renderer.moreContentButton?.buttonRenderer?.text?.runs?.firstOrNull()?.text
                ?: return null
            endpoint = renderer.title?.runs?.firstNotNullOfOrNull { it.navigationEndpoint?.browseEndpoint }
                ?: moreEndpoint?.browseEndpoint
                ?: renderer.bottomEndpoint?.browseEndpoint
            sourceKey = endpoint?.sectionIdentityKey()
                ?: titleRun?.navigationEndpoint?.anyWatchEndpoint?.sectionIdentityKey()
                ?: moreEndpoint?.browseEndpoint?.sectionIdentityKey()
                ?: renderer.bottomEndpoint?.browseEndpoint?.sectionIdentityKey()
            items = renderer.contents.orEmpty().mapNotNull {
                it.musicResponsiveListItemRenderer?.toIosMediaItemOrNull()
            }
        }
        musicPlaylistShelfRenderer != null -> {
            val renderer = musicPlaylistShelfRenderer ?: return null
            title = fallbackTitle?.takeIf(String::isNotBlank) ?: return null
            endpoint = null
            sourceKey = renderer.playlistId?.takeIf(String::isNotBlank)?.let { "playlist-shelf:$it" }
            items = renderer.contents.mapNotNull {
                it.musicResponsiveListItemRenderer?.toIosMediaItemOrNull()
            }
        }
        gridRenderer != null -> {
            val renderer = gridRenderer ?: return null
            val titleRuns = renderer.header?.gridHeaderRenderer?.title?.runs.orEmpty()
            val titleRun = titleRuns.firstOrNull()
            title = titleRun?.text ?: return null
            endpoint = renderer.header?.gridHeaderRenderer?.title?.runs?.firstNotNullOfOrNull {
                it.navigationEndpoint?.browseEndpoint
            }
            sourceKey = endpoint?.sectionIdentityKey()
                ?: titleRun?.navigationEndpoint?.anyWatchEndpoint?.sectionIdentityKey()
            items = renderer.items.mapNotNull { it.musicTwoRowItemRenderer?.toIosMediaItemOrNull() }
        }
        musicCardShelfRenderer != null -> {
            val renderer = musicCardShelfRenderer ?: return null
            title = renderer.title.runs?.firstOrNull()?.text ?: return null
            endpoint = renderer.onTap.browseEndpoint
            sourceKey = endpoint?.sectionIdentityKey()
            items = renderer.contents.orEmpty().mapNotNull {
                it.musicResponsiveListItemRenderer?.toIosMediaItemOrNull()
            }
        }
        itemSectionRenderer != null -> {
            val renderer = itemSectionRenderer ?: return null
            val titleRuns = renderer.header?.itemSectionTabbedHeaderRenderer?.title?.runs.orEmpty()
            val titleRun = titleRuns.firstOrNull()
            title = titleRun?.text
                ?: return null
            endpoint = titleRuns.firstNotNullOfOrNull { it.navigationEndpoint?.browseEndpoint }
            sourceKey = endpoint?.sectionIdentityKey()
                ?: titleRun?.navigationEndpoint?.anyWatchEndpoint?.sectionIdentityKey()
            items = renderer.contents.orEmpty().mapNotNull {
                it.musicResponsiveListItemRenderer?.toIosMediaItemOrNull()
            }
        }
        else -> return null
    }
    val visible = items.filter { !hideExplicit || !it.explicit }
    if (visible.isEmpty()) return null
    val isYouTubePlaylists = visible.all {
        it.kind == "playlist" && it.id.startsWith("RDCLAK5")
    }
    val moreItem = endpoint?.let { browseEndpoint ->
        browseEndpoint.toIosBrowseItem(
            title,
            kind = when {
                browseEndpoint.isArtistEndpoint || browseEndpoint.isProfile -> "artist"
                browseEndpoint.params != null && browseEndpoint.browseId.startsWith("FEmusic_new_releases") ->
                    "newReleases"
                browseEndpoint.params != null && browseEndpoint.browseId.startsWith("FEmusic_listen_again") ->
                    "browse"
                browseEndpoint.params != null && browseEndpoint.browseId.startsWith("FEmusic_library") ->
                    "library"
                browseEndpoint.params != null && isYouTubePlaylists -> "moodAndGenres"
                else -> null
            },
        )
    }
    return IosMediaSection(title, visible, moreItem, sourceKey)
}

private fun List<SectionListRenderer.Content>?.toIosMediaSections(
    hideExplicit: Boolean,
    fallbackTitle: String? = null,
): List<IosMediaSection> =
    orEmpty().mapNotNull { it.toIosMediaSection(hideExplicit, fallbackTitle) }

private fun List<GridRenderer.Item>.toIosLibraryItems(hideExplicit: Boolean): List<IosMediaItem> =
    mapNotNull { it.musicTwoRowItemRenderer?.toIosMediaItemOrNull() }
        .filter { !hideExplicit || !it.explicit }
        .distinctBy { "${it.kind}:${it.id}" }

private fun List<MusicResponsiveListItemRenderer>.toIosLibraryItems(
    hideExplicit: Boolean,
): List<IosMediaItem> =
    mapNotNull { it.toIosMediaItemOrNull() }
        .filter { !hideExplicit || !it.explicit }
        .distinctBy { "${it.kind}:${it.id}" }

private suspend fun fetchIosLibraryPage(
    browseId: String?,
    continuation: String?,
    hideExplicit: Boolean,
): IosBridgeResponse {
    val response = if (continuation == null) {
        YouTube.extractionTransport().innerTube.browse(
            client = WEB_REMIX,
            browseId = requireNotNull(browseId),
            setLogin = true,
        ).body<BrowseResponse>()
    } else {
        YouTube.extractionTransport().innerTube.browse(
            client = WEB_REMIX,
            continuation = continuation,
            setLogin = true,
        ).body<BrowseResponse>()
    }
    return response.toIosLibraryPage(continuation, hideExplicit)
}

internal fun BrowseResponse.toIosLibraryPage(continuation: String?, hideExplicit: Boolean): IosBridgeResponse {
    val sectionList = contents?.singleColumnBrowseResultsRenderer?.tabs?.firstOrNull()
        ?.tabRenderer?.content?.sectionListRenderer
        ?: contents?.twoColumnBrowseResultsRenderer?.secondaryContents?.sectionListRenderer
        ?: contents?.sectionListRenderer
    val sectionContents = sectionList?.contents.orEmpty()
    val continuationData = continuationContents
    val gridContinuation = continuationData?.gridContinuation
    val musicShelfContinuation = continuationData?.musicShelfContinuation
    val sectionListContinuation = continuationData?.sectionListContinuation
    val appendItems = onResponseReceivedActions?.flatMap {
        it.appendContinuationItemsAction?.continuationItems.orEmpty()
    }.orEmpty()
    check(
        if (continuation == null) sectionList != null
        else continuationData != null || onResponseReceivedActions != null
    ) { "YouTube returned an invalid library page." }
    val items = when {
        gridContinuation != null ->
            gridContinuation.items.toIosLibraryItems(hideExplicit)
        musicShelfContinuation != null ->
            musicShelfContinuation.contents.orEmpty()
                .mapNotNull { it.musicResponsiveListItemRenderer }
                .toIosLibraryItems(hideExplicit)
        sectionListContinuation != null -> sectionListContinuation.contents.orEmpty().flatMap { content ->
            val grid = content.gridRenderer
            val shelf = content.musicShelfRenderer
            when {
                grid != null -> grid.items.toIosLibraryItems(hideExplicit)
                shelf != null -> shelf.contents.orEmpty()
                    .mapNotNull { it.musicResponsiveListItemRenderer }
                    .toIosLibraryItems(hideExplicit)
                content.itemSectionRenderer != null -> content.itemSectionRenderer?.contents.orEmpty()
                    .mapNotNull { it.musicResponsiveListItemRenderer }
                    .toIosLibraryItems(hideExplicit)
                else -> emptyList()
            }
        }.distinctBy { "${it.kind}:${it.id}" }
        appendItems.isNotEmpty() -> appendItems.mapNotNull { it.musicResponsiveListItemRenderer }
            .toIosLibraryItems(hideExplicit)
        sectionContents.isNotEmpty() -> sectionContents.flatMap { content ->
            val grid = content.gridRenderer
            val shelf = content.musicShelfRenderer
            when {
                grid != null -> grid.items.toIosLibraryItems(hideExplicit)
                shelf != null -> shelf.contents.orEmpty()
                    .mapNotNull { it.musicResponsiveListItemRenderer }
                    .toIosLibraryItems(hideExplicit)
                content.musicCardShelfRenderer != null -> content.musicCardShelfRenderer
                    ?.contents.orEmpty()
                    .mapNotNull { it.musicResponsiveListItemRenderer?.toIosMediaItemOrNull() }
                content.itemSectionRenderer != null -> content.itemSectionRenderer?.contents.orEmpty()
                    .mapNotNull { it.musicResponsiveListItemRenderer }
                    .toIosLibraryItems(hideExplicit)
                else -> emptyList()
            }
        }.distinctBy { "${it.kind}:${it.id}" }
        else -> emptyList()
    }
    val nextContinuation = continuationData?.gridContinuation?.continuations?.getContinuation()
        ?: continuationData?.musicShelfContinuation?.continuations?.getContinuation()
        ?: continuationData?.sectionListContinuation?.continuations?.getContinuation()
        ?: appendItems.getContinuation()
        ?: sectionContents?.firstNotNullOfOrNull { content ->
            content.gridRenderer?.continuations?.getContinuation()
                ?: content.musicShelfRenderer?.continuations?.getContinuation()
        }
    return IosBridgeResponse(items = items, continuation = nextContinuation)
}

internal suspend fun fetchIosPlaylistSongs(
    playlistId: String,
    continuation: String?,
    setLogin: Boolean,
    hideExplicit: Boolean,
): IosBridgeResponse {
    val sharedTransport = YouTube.extractionTransport().innerTube
    val innerTube = if (setLogin) sharedTransport else sharedTransport.createIsolatedSession(includeAccount = false)
    val response = try {
        if (continuation == null) {
            innerTube.browse(
                client = WEB_REMIX,
                browseId = "VL$playlistId",
                setLogin = setLogin,
            ).body<BrowseResponse>()
        } else {
            innerTube.browse(
                client = WEB_REMIX,
                continuation = continuation,
                browseId = "",
                setLogin = setLogin,
            ).body<BrowseResponse>()
        }
    } finally {
        if (!setLogin) innerTube.close()
    }

    val initialSections = response.contents?.twoColumnBrowseResultsRenderer?.secondaryContents
        ?.sectionListRenderer?.contents.orEmpty() +
        response.contents?.singleColumnBrowseResultsRenderer?.tabs?.firstOrNull()
            ?.tabRenderer?.content?.sectionListRenderer?.contents.orEmpty()
    val continuationSections = response.continuationContents?.sectionListContinuation?.contents.orEmpty()
    check(
        if (continuation == null) {
            initialSections.any { it.musicPlaylistShelfRenderer != null || it.musicShelfRenderer != null }
        } else {
            response.continuationContents != null || response.onResponseReceivedActions != null
        }
    ) { "YouTube returned an invalid playlist page." }
    val rows = initialSections.flatMap {
        it.musicPlaylistShelfRenderer?.contents ?: it.musicShelfRenderer?.contents.orEmpty()
    } +
        continuationSections.flatMap {
            it.musicPlaylistShelfRenderer?.contents ?: it.musicShelfRenderer?.contents.orEmpty()
        } +
        response.continuationContents?.musicPlaylistShelfContinuation?.contents.orEmpty() +
        response.continuationContents?.musicShelfContinuation?.contents.orEmpty() +
        response.onResponseReceivedActions?.flatMap {
            it.appendContinuationItemsAction?.continuationItems.orEmpty()
        }.orEmpty()
    val items = rows.mapNotNull { it.musicResponsiveListItemRenderer?.toIosMediaItemOrNull() }
        .filter { !hideExplicit || !it.explicit }
        .distinctBy { "${it.kind}:${it.id}" }
    val nextContinuation = response.continuationContents?.sectionListContinuation?.continuations?.getContinuation()
        ?: response.continuationContents?.musicPlaylistShelfContinuation?.continuations?.getContinuation()
        ?: response.continuationContents?.musicShelfContinuation?.continuations?.getContinuation()
        ?: response.onResponseReceivedActions?.asSequence()
            ?.mapNotNull { it.appendContinuationItemsAction?.continuationItems?.getContinuation() }
            ?.firstOrNull()
        ?: initialSections.firstNotNullOfOrNull { section ->
            section.musicPlaylistShelfRenderer?.let { shelf ->
                shelf.contents.getContinuation() ?: shelf.continuations?.getContinuation()
            } ?: section.musicShelfRenderer?.let { shelf ->
                shelf.contents.orEmpty().getContinuation() ?: shelf.continuations?.getContinuation()
            }
        }
    return IosBridgeResponse(items = items, continuation = nextContinuation)
}

fun fetchIosHome(
    hideExplicit: Boolean,
    params: String?,
    continuation: String?,
    completion: (String) -> Unit,
) = iosRequest(completion) {
    // Mirrors Android YouTube.home(): exactly one page per request. The next page is
    // fetched by the caller with the returned continuation token, so pages are never
    // eagerly followed and merged here (that duplication is what the old title-based
    // filtering in Swift was papering over).
    val response = if (continuation == null) {
        YouTube.extractionTransport().innerTube
            .browse(WEB_REMIX, browseId = "FEmusic_home", params = params)
            .body<BrowseResponse>()
    } else {
        YouTube.extractionTransport().innerTube
            .browse(WEB_REMIX, continuation = continuation)
            .body<BrowseResponse>()
    }
    val sectionList = if (continuation == null) {
        response.contents?.singleColumnBrowseResultsRenderer?.tabs?.firstOrNull()
            ?.tabRenderer?.content?.sectionListRenderer
    } else {
        null
    }
    val sectionContents = if (continuation == null) {
        sectionList?.contents.orEmpty()
    } else {
        response.continuationContents?.sectionListContinuation?.contents.orEmpty()
    }
    val sections = sectionContents.mapNotNull { content ->
        content.musicCarouselShelfRenderer
            ?.let { renderer -> HomePage.Section.fromMusicCarouselShelfRenderer(renderer) }
            ?.toIosMediaSection(hideExplicit)
    }
    val chips = if (continuation == null) {
        sectionList?.header?.chipCloudRenderer?.chips.orEmpty().mapNotNull {
            HomePage.Chip.fromChipCloudChipRenderer(it)
        }.mapNotNull { chip ->
            val endpoint = chip.endpoint
            endpoint?.params?.takeIf { endpoint.browseId == "FEmusic_home" }
                ?.let { IosHomeChip(chip.title, it) }
        }
    } else {
        emptyList()
    }
    val next = sectionList?.continuations?.getContinuation()
        ?: response.continuationContents?.sectionListContinuation?.continuations?.getContinuation()

    val resultSections = sections.toMutableList()
    if (continuation == null && params == null) {
        // Local-only "Keep listening" row, first page only so pagination cannot repeat it.
        // Speed dial and similar recommendations are rendered by Swift from their own
        // sources (like Android's separate flows), not injected into the home sections.
        val recent = withIosDatabase { it.recentHistory(100) }
        if (recent.isNotEmpty()) {
            resultSections.add(0, IosMediaSection("Keep listening", recent))
        }
    }
    IosBridgeResponse(
        sections = resultSections,
        chips = chips,
        continuation = next.takeIf { sections.isNotEmpty() },
    )
}

fun fetchIosExplore(hideExplicit: Boolean, completion: (String) -> Unit) = iosRequest(completion) {
    val (page, newMixes, moodsAndGenres) = coroutineScope {
        val page = async { YouTube.explore().getOrThrow() }
        val mixes = async { YouTube.newReleasesMixesPlaylists().getOrThrow().newMixesPlaylists }
        val moods = async {
            fetchIosMoodAndGenresSections()
                .flatMap { it.items }
                .distinctBy { it.id to it.params }
        }
        Triple(page.await(), mixes.await(), moods.await())
    }
    IosBridgeResponse(
        sections = buildList {
            newMixes.iosItems(hideExplicit).takeIf { it.isNotEmpty() }?.let {
                add(IosMediaSection("New mixes", it))
            }
            page?.newReleaseAlbums?.iosItems(hideExplicit)?.takeIf { it.isNotEmpty() }?.let {
                add(
                    IosMediaSection(
                        "New releases",
                        it,
                        IosMediaItem(
                            id = "FEmusic_new_releases_albums",
                            title = "New releases",
                            subtitle = "",
                            thumbnail = "",
                            kind = "genre",
                        ),
                    ),
                )
            }
            page?.newClips?.iosItems(hideExplicit)?.takeIf { it.isNotEmpty() }?.let {
                add(
                    IosMediaSection(
                        "New clips",
                        it,
                        IosMediaItem(
                            id = "FEmusic_new_releases_videos",
                            title = "New clips",
                            subtitle = "",
                            thumbnail = "",
                            kind = "genre",
                        ),
                    ),
                )
            }
            moodsAndGenres.takeIf { it.isNotEmpty() }?.let { genres ->
                add(
                    IosMediaSection(
                        title = "Moods and genres",
                        items = genres,
                        moreItem = IosMediaItem(
                            id = "moodAndGenres",
                            title = "Moods and genres",
                            subtitle = "",
                            thumbnail = "",
                            kind = "moodAndGenres",
                        ),
                    ),
                )
            }
        },
    )
}

fun searchIosMusic(
    query: String,
    category: String,
    hideExplicit: Boolean,
    continuation: String?,
    completion: (String) -> Unit,
) = iosRequest(completion) {
    require(query.isNotBlank()) { "Enter a search term." }
    if (category == "all") {
        require(continuation == null) { "Search summaries do not support pagination." }
        val summary = YouTube.searchSummary(query.trim()).getOrThrow()
        return@iosRequest IosBridgeResponse(
            sections = summary.summaries.mapNotNull { section ->
                val items = section.items.iosItems(hideExplicit)
                items.takeIf { it.isNotEmpty() }?.let {
                    IosMediaSection(
                        title = section.title,
                        items = it,
                        sourceKey = "search:${section.sectionType}",
                    )
                }
            },
        )
    }
    val filter = when (category) {
        "songs" -> YouTube.SearchFilter.FILTER_SONG
        "videos" -> YouTube.SearchFilter.FILTER_VIDEO
        "albums" -> YouTube.SearchFilter.FILTER_ALBUM
        "artists" -> YouTube.SearchFilter.FILTER_ARTIST
        "profiles" -> YouTube.SearchFilter.FILTER_PROFILE
        "playlists" -> YouTube.SearchFilter.FILTER_FEATURED_PLAYLIST
        "community" -> YouTube.SearchFilter.FILTER_COMMUNITY_PLAYLIST
        else -> throw IllegalArgumentException("Unsupported search category.")
    }
    val page = if (continuation == null) {
        YouTube.search(query.trim(), filter).getOrThrow()
    } else {
        YouTube.searchContinuation(continuation).getOrThrow()
    }
    IosBridgeResponse(items = page.items.iosItems(hideExplicit), continuation = page.continuation)
}

private suspend fun fetchIosGenrePage(
    id: String,
    params: String?,
    continuation: String?,
    hideExplicit: Boolean,
): IosBridgeResponse {
    val innerTube = YouTube.extractionTransport().innerTube
    val response = if (continuation == null) {
        innerTube.browse(WEB_REMIX, browseId = id, params = params).body<BrowseResponse>()
    } else {
        innerTube.browse(WEB_REMIX, continuation = continuation).body<BrowseResponse>()
    }
    val sectionList = response.contents?.singleColumnBrowseResultsRenderer?.tabs?.firstOrNull()
        ?.tabRenderer?.content?.sectionListRenderer
    val continuedSections = response.continuationContents?.sectionListContinuation?.contents
        .toIosMediaSections(hideExplicit)
    val continuedItems = when {
        response.continuationContents?.gridContinuation != null ->
            response.continuationContents?.gridContinuation?.items?.toIosLibraryItems(hideExplicit).orEmpty()
        response.continuationContents?.musicShelfContinuation != null ->
            response.continuationContents?.musicShelfContinuation?.contents.orEmpty()
                .mapNotNull { it.musicResponsiveListItemRenderer?.toIosMediaItemOrNull() }
                .filter { !hideExplicit || !it.explicit }
        else -> emptyList()
    }
    val initialItems = sectionList?.contents.orEmpty().flatMap { content ->
        content.gridRenderer?.items?.mapNotNull { it.musicTwoRowItemRenderer?.toIosMediaItemOrNull() }
            ?: content.musicCarouselShelfRenderer?.contents?.mapNotNull {
                it.musicTwoRowItemRenderer?.toIosMediaItemOrNull()
            }
            ?: emptyList()
    }.filter { !hideExplicit || !it.explicit }
    val title = response.header?.musicHeaderRenderer?.title?.runs?.firstOrNull()?.text
        ?: when (id) {
            "FEmusic_new_releases_videos" -> "New clips"
            "FEmusic_new_releases_albums" -> "New releases"
            else -> "Explore"
        }
    val sections = when {
        continuation == null -> sectionList?.contents.toIosMediaSections(hideExplicit, title).ifEmpty {
            initialItems.takeIf { it.isNotEmpty() }?.let { listOf(IosMediaSection(title, it)) }.orEmpty()
        }
        continuedSections.isNotEmpty() -> continuedSections
        continuedItems.isNotEmpty() -> listOf(IosMediaSection(title, continuedItems))
        else -> emptyList()
    }
    val nextContinuation = sectionList?.continuations?.getContinuation()
        ?: sectionList?.contents?.firstNotNullOfOrNull { content ->
            content.gridRenderer?.continuations?.getContinuation()
                ?: content.musicShelfRenderer?.continuations?.getContinuation()
                ?: content.musicPlaylistShelfRenderer?.continuations?.getContinuation()
        }
        ?: response.continuationContents?.sectionListContinuation?.continuations?.getContinuation()
        ?: response.continuationContents?.gridContinuation?.continuations?.getContinuation()
        ?: response.continuationContents?.musicPlaylistShelfContinuation?.continuations?.getContinuation()
        ?: response.continuationContents?.musicShelfContinuation?.continuations?.getContinuation()
        ?: response.onResponseReceivedActions?.asSequence()
            ?.mapNotNull { it.appendContinuationItemsAction?.continuationItems?.getContinuation() }
            ?.firstOrNull()
    return IosBridgeResponse(sections = sections, continuation = nextContinuation)
}

fun fetchIosCachedCollection(
    kind: String,
    id: String,
    params: String?,
    hideExplicit: Boolean,
    completion: (String) -> Unit,
) = iosLocalRequest(completion) {
    require(kind in setOf("album", "artist", "playlist", "artistItems") && id.isNotBlank()) {
        "Invalid collection identifier."
    }
    val key = iosCollectionKey(kind, id, params)
    withIosDatabase { db ->
        var cached = iosCollectionStore.load(key)
        if (cached == null && kind == "album") {
            val saved = db.cachedIosAlbumResponse(id)
            if (saved != null) {
                db.transaction {
                    iosCollectionStore.writePage(
                        key, saved, continuation = null,
                        fetchedAt = Clock.System.now().epochSeconds - 8 * 24 * 60 * 60,
                    )
                }
                cached = iosCollectionStore.load(key)
            }
        }
        (cached ?: IosBridgeResponse()).filterIosExplicit(hideExplicit)
    }
}

fun fetchIosCollection(
    kind: String,
    id: String,
    params: String?,
    hideExplicit: Boolean,
    continuation: String?,
    playlistId: String?,
    completion: (String) -> Unit,
) = iosRequest(completion) {
    require(id.isNotBlank()) { "Missing collection identifier." }
    val useLogin = !YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse
    val cacheKey = if (kind in setOf("album", "artist", "playlist", "artistItems")) {
        iosCollectionKey(kind, id, params)
    } else if (kind == "playlistRelated" && continuation != null) {
        iosCollectionKey("playlist", id, null)
    } else {
        null
    }
    val fetchHideExplicit = if (cacheKey != null) false else hideExplicit
    var result = when {
        kind == "playlistRelated" && continuation != null -> {
            val page = YouTube.playlistContinuation(continuation, setLogin = useLogin).getOrThrow()
            IosBridgeResponse(
                sections = page.similarPlaylists.iosItems(fetchHideExplicit).takeIf { it.isNotEmpty() }?.let {
                    listOf(IosMediaSection("Similar playlists", it))
                }.orEmpty(),
                relatedContinuation = page.continuation,
            )
        }
        kind == "playlist" -> {
            val normalizedPlaylistId = id.removePrefix("VL")
            if (continuation == null) {
                val page = YouTube.playlist(normalizedPlaylistId, setLogin = useLogin).getOrThrow()
                IosBridgeResponse(
                    items = page.songs.iosItems(fetchHideExplicit).map { it.copy(playlistId = normalizedPlaylistId) },
                    collection = page.playlist.toIosMediaItem(),
                    continuation = page.songsContinuation,
                    relatedContinuation = page.continuation,
                )
            } else {
                val page = YouTube.playlistContinuation(continuation, setLogin = useLogin).getOrThrow()
                IosBridgeResponse(
                    items = page.songs.iosItems(fetchHideExplicit).map { it.copy(playlistId = normalizedPlaylistId) },
                    sections = page.similarPlaylists.iosItems(fetchHideExplicit).takeIf { it.isNotEmpty() }?.let {
                        listOf(IosMediaSection("Similar playlists", it))
                    }.orEmpty(),
                    continuation = page.continuation,
                )
            }
        }
        kind == "album" -> {
            val page = if (continuation == null || playlistId.isNullOrBlank()) {
                YouTube.album(id, withSongs = false)?.getOrThrow()
                    ?: throw IllegalStateException("Album details are unavailable.")
            } else {
                null
            }
            val resolvedPlaylistId = page?.album?.playlistId ?: playlistId
                ?: throw IllegalStateException("Album playlist identifier is unavailable.")
            fetchIosPlaylistSongs(
                resolvedPlaylistId,
                continuation,
                setLogin = false,
                hideExplicit = fetchHideExplicit,
            ).let { result ->
                result.copy(
                    items = result.items.map { song ->
                        song.copy(
                            album = page?.album?.toIosMediaItem()?.album ?: song.album,
                            artists = song.artists.ifEmpty {
                                page?.album?.artists.orEmpty().map { it.toIosArtistMetadata() }
                            },
                        )
                    },
                    collection = page?.album?.toIosMediaItem(),
                    sections = page?.otherVersions?.iosItems(fetchHideExplicit)?.takeIf { it.isNotEmpty() }?.let {
                        listOf(IosMediaSection("Other versions", it))
                    }.orEmpty(),
                )
            }
        }
        kind == "artist" -> {
            val page = YouTube.artist(id).getOrThrow()
            val artist = page.artist.toIosMediaItem().copy(
                subtitle = listOfNotNull(page.monthlyListenerCount, page.subscriberCountText)
                    .joinToString(" • ")
                    .ifBlank { "Artist" },
                description = page.description,
                subscriberCountText = page.subscriberCountText,
                monthlyListenerCount = page.monthlyListenerCount,
                banner = page.banner?.toIosArtworkUrl(),
            )
            // Like Android's ArtistViewModel, song sections are expanded through their "more" endpoint.
            val sections = coroutineScope {
                page.sections.map { section ->
                    async {
                        val endpoint = section.moreEndpoint
                        val expanded = if (endpoint != null && section.items.firstOrNull() is SongItem) {
                            YouTube.artistItems(BrowseEndpoint(endpoint.browseId, endpoint.params)).getOrNull()
                                ?.items?.filterIsInstance<SongItem>()
                                ?.iosItems(fetchHideExplicit)
                                ?.takeIf { it.isNotEmpty() }
                        } else null
                        val owner = Artist(page.artist.title, page.artist.id)
                        val items = expanded ?: section.items.map {
                            if (it is AlbumItem && it.artists.isNullOrEmpty()) it.copy(artists = listOf(owner)) else it
                        }.iosItems(fetchHideExplicit)
                        items.takeIf { it.isNotEmpty() }?.let {
                            IosMediaSection(
                                section.title,
                                it,
                                endpoint?.toIosBrowseItem(section.title, kind = "artistItems"),
                            )
                        }
                    }
                }.awaitAll().filterNotNull()
            }
            IosBridgeResponse(sections = sections, collection = artist)
        }
        kind == "artistItems" && continuation != null -> {
            val page = YouTube.artistItemsContinuation(continuation).getOrThrow()
            IosBridgeResponse(items = page.items.iosItems(fetchHideExplicit), continuation = page.continuation)
        }
        kind == "artistItems" -> {
            val page = YouTube.artistItems(BrowseEndpoint(id, params)).getOrThrow()
            val items = page.items.iosItems(fetchHideExplicit)
            if (items.all { it.kind == "song" }) {
                IosBridgeResponse(items = items, continuation = page.continuation)
            } else {
                IosBridgeResponse(
                    sections = items.takeIf { it.isNotEmpty() }?.let {
                        listOf(IosMediaSection(page.title.ifBlank { "More" }, it))
                    }.orEmpty(),
                    continuation = page.continuation,
                )
            }
        }
        kind == "newReleases" -> {
            val albums = YouTube.newReleaseAlbums().getOrThrow().iosItems(hideExplicit)
            IosBridgeResponse(sections = albums.takeIf { it.isNotEmpty() }?.let {
                listOf(IosMediaSection("New releases", it))
            }.orEmpty())
        }
        kind == "browse" || kind == "youtubeBrowse" || kind == "genre" -> {
            fetchIosGenrePage(id, params, continuation, hideExplicit)
        }
        kind == "moodAndGenres" -> {
            IosBridgeResponse(sections = fetchIosMoodAndGenresSections())
        }
        else -> throw IllegalArgumentException("Unsupported collection type.")
    }
    if (cacheKey != null && continuation == null && kind in setOf("album", "playlist", "artistItems") &&
        result.continuation != null && withIosDatabase { iosCollectionStore.needsCompleteRefresh(cacheKey, result) }
    ) {
        val items = result.items.toMutableList()
        val sections = result.sections.toMutableList()
        val seen = mutableSetOf<String>()
        var next = result.continuation
        while (next != null) {
            check(iosCollectionKey(kind, id, params) == cacheKey) {
                "The account or content language changed while loading this collection."
            }
            check(seen.add(next)) { "YouTube returned a repeated collection continuation." }
            if (kind == "album") {
                val albumPlaylistId = result.collection?.playlistId
                    ?: throw IllegalStateException("Album playlist identifier is unavailable.")
                val page = fetchIosPlaylistSongs(albumPlaylistId, next, setLogin = false, hideExplicit = false)
                items += page.items.map { song ->
                    song.copy(
                        album = result.collection?.album ?: song.album,
                        artists = song.artists.ifEmpty { result.collection?.artists.orEmpty() },
                    )
                }
                next = page.continuation
            } else if (kind == "playlist") {
                val page = YouTube.playlistContinuation(next, setLogin = useLogin).getOrThrow()
                items += page.songs.iosItems(hideExplicit = false).map { it.copy(playlistId = cacheKey.id) }
                page.similarPlaylists.iosItems(hideExplicit = false).takeIf { it.isNotEmpty() }?.let {
                    sections += IosMediaSection("Similar playlists", it)
                }
                next = page.continuation
            } else {
                val page = YouTube.artistItemsContinuation(next).getOrThrow()
                val pageItems = page.items.iosItems(hideExplicit = false)
                if (pageItems.all { it.kind == "song" }) {
                    items += pageItems
                } else if (pageItems.isNotEmpty()) {
                    if (sections.isEmpty()) {
                        sections += IosMediaSection("More", pageItems)
                    } else {
                        val lastIndex = sections.lastIndex
                        sections[lastIndex] = sections[lastIndex].copy(
                            items = sections[lastIndex].items + pageItems
                        )
                    }
                }
                next = page.continuation
            }
        }
        result = result.copy(items = items, sections = sections, continuation = null)
    }
    if (cacheKey != null) {
        check(iosCollectionKey(cacheKey.kind, id, if (kind == "playlistRelated") null else params) == cacheKey) {
            "The account or content language changed while loading this collection."
        }
        withIosDatabase { db ->
            if (kind == "playlistRelated") {
                db.transaction {
                    iosCollectionStore.writeRelatedPage(cacheKey, result, requireNotNull(continuation))
                }
            } else {
                db.saveIosCollectionPage(
                    iosDriver, iosCollectionStore, cacheKey, result, continuation, Clock.System.now().epochSeconds,
                )
            }
        }
        result.filterIosExplicit(hideExplicit)
    } else {
        result
    }
}

internal suspend fun fetchIosYouTubeLibraryPage(
    category: String,
    hideExplicit: Boolean,
    continuation: String?,
): IosBridgeResponse {
    check(!YouTube.cookie.isNullOrBlank() && YouTube.useLoginForBrowse) { "Sign in to YouTube Music first."     }
    val page = if (category == "songs") {
        fetchIosPlaylistSongs("LM", continuation, setLogin = true, hideExplicit = hideExplicit)
            .let { page ->
                page.copy(items = page.items.map { it.copy(remoteLiked = true) })
            }
    } else if (continuation != null) {
        fetchIosLibraryPage(null, continuation, hideExplicit)
    } else {
        val browseId = when (category) {
            "albums" -> "FEmusic_liked_albums"
            "artists" -> "FEmusic_library_corpus_artists"
            "profiles" -> "FEmusic_library_user_profile_channels_list"
            "playlists" -> "FEmusic_liked_playlists"
            else -> throw IllegalArgumentException("Unsupported library category.")
        }
        fetchIosLibraryPage(browseId, null, hideExplicit)
    }
    return page
}

internal fun NextResult.toIosRadioResponse(hideExplicit: Boolean): IosBridgeResponse {
    val visible = items.withIndex().filter { (index, item) ->
        !hideExplicit || !item.explicit || index == currentIndex
    }
    val selected = currentIndex?.let { index -> visible.indexOfFirst { it.index == index }.takeIf { it >= 0 } }
    return IosBridgeResponse(
        items = visible.map { it.value.toIosMediaItem() },
        continuation = continuation,
        radioEndpoint = endpoint,
        currentIndex = selected,
    )
}

fun fetchIosRadio(
    endpointJson: String,
    continuation: String?,
    hideExplicit: Boolean,
    completion: (String) -> Unit,
) = iosRequest(completion) {
    val endpoint = iosJson.decodeFromString<WatchEndpoint>(endpointJson)
    require(!endpoint.videoId.isNullOrBlank() || !endpoint.playlistId.isNullOrBlank()) {
        "Missing radio endpoint."
    }
    YouTube.next(endpoint, continuation).getOrThrow().toIosRadioResponse(hideExplicit)
}
