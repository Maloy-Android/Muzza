import AVFoundation
import Foundation
import Shared

struct MuzzaLiveItem: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let thumbnail: String
    let kind: String
    let params: String?
    let explicit: Bool?
    let duration: Int?
    let entryId: Int64?
    let downloadPath: String?
    let remoteLiked: Bool?
    var artists: [MuzzaArtistMetadata]? = nil
    var album: MuzzaAlbumMetadata? = nil
    var playlistId: String? = nil
    var playlistTitle: String? = nil
    var isEditable: Bool? = nil
    var isVideoSong: Bool? = nil
    var stripeColor: Int64? = nil
    var radioEndpoint: MuzzaRadioEndpoint? = nil
    var year: Int? = nil
    var releaseDate: String? = nil
    var description: String? = nil
    var songCountText: String? = nil
    var authorAvatarUrl: String? = nil
    var subscriberCountText: String? = nil
    var monthlyListenerCount: String? = nil
    var banner: String? = nil
    var playedAt: String? = nil
}

extension MuzzaLiveItem {
    var mediaIdentity: MuzzaMediaIdentity {
        MuzzaMediaRules.mediaIdentity(kind: kind, id: id, params: params)
    }

    func withSubtitle(_ subtitle: String) -> MuzzaLiveItem {
        MuzzaLiveItem(
            id: id, title: title, subtitle: subtitle, thumbnail: thumbnail, kind: kind, params: params,
            explicit: explicit, duration: duration, entryId: entryId, downloadPath: downloadPath,
            remoteLiked: remoteLiked, artists: artists, album: album, playlistId: playlistId,
            playlistTitle: playlistTitle, isEditable: isEditable, isVideoSong: isVideoSong,
            stripeColor: stripeColor, radioEndpoint: radioEndpoint, year: year, releaseDate: releaseDate,
            description: description, songCountText: songCountText, authorAvatarUrl: authorAvatarUrl,
            subscriberCountText: subscriberCountText, monthlyListenerCount: monthlyListenerCount,
            banner: banner, playedAt: playedAt
        )
    }

    var hasGenericSubtitle: Bool { ["", "Album", "Playlist", "Single", "EP"].contains(subtitle) }

    var libraryPlaylistIdentity: MuzzaLibraryPlaylistIdentity {
        MuzzaLibraryPlaylistIdentity(id: id, kind: kind)
    }

    var playlistArtworkKey: String {
        kind == "playlist"
            ? "remote:" + MuzzaPlaylistOverlayStore<MuzzaLiveItem>.canonicalID(id)
            : id
    }
}

struct MuzzaCollectionRoute: Identifiable, Hashable {
    let resourceID: String
    let kind: String
    let params: String?
    let title: String?

    var id: String {
        "\(kind):\(resourceID):\(params ?? ""):\(title ?? "")"
    }

    init(item: MuzzaLiveItem, title: String? = nil) {
        resourceID = item.id
        kind = item.kind
        params = item.params
        self.title = title
    }

    init(id: String, kind: String, params: String? = nil, title: String? = nil) {
        resourceID = id
        self.kind = kind
        self.params = params
        self.title = title
    }
}

struct MuzzaArtistMetadata: Codable, Hashable {
    let id: String?
    let name: String
    let thumbnail: String?
    let isProfile: Bool?
}

struct MuzzaLibraryArtist {
    let item: MuzzaLiveItem
    let songCount: Int
}

struct MuzzaLibraryPlaylistIdentity: Hashable {
    let id: String
    let kind: String
}

struct MuzzaLibraryFilterSnapshot {
    let artists: [MuzzaLibraryArtist]
    let likedPlaylists: Set<MuzzaLibraryPlaylistIdentity>
    let localPlaylists: Set<MuzzaLibraryPlaylistIdentity>
}

struct MuzzaAlbumMetadata: Codable, Hashable {
    let id: String
    let title: String
    let thumbnail: String? = nil
    let year: Int? = nil
    let releaseDate: String? = nil
    let artists: [MuzzaArtistMetadata]? = nil
}

struct MuzzaLiveSection: Codable {
    let title: String
    let items: [MuzzaLiveItem]
    let moreItem: MuzzaLiveItem?
    let sourceKey: String?
    let watchEndpoint: MuzzaRadioEndpoint?

    init(
        title: String,
        items: [MuzzaLiveItem],
        moreItem: MuzzaLiveItem? = nil,
        sourceKey: String? = nil,
        watchEndpoint: MuzzaRadioEndpoint? = nil
    ) {
        self.title = title
        self.items = items
        self.moreItem = moreItem
        self.sourceKey = sourceKey
        self.watchEndpoint = watchEndpoint
    }

    var stableIdentity: String {
        if let sourceKey, !sourceKey.isEmpty { return "source:\(sourceKey)" }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let endpoint = moreItem.map { "\($0.kind):\($0.id)" } ?? ""
        return "section:\(title)|\(endpoint)"
    }
}

struct MuzzaHomeChip: Codable, Identifiable {
    let title: String
    let params: String
    var id: String { params }
}

struct MuzzaAccountProfile: Codable {
    let name: String
    let email: String?
    let channelHandle: String?
    let thumbnailUrl: String?
}

struct MuzzaRadioEndpoint: Codable, Hashable {
    let videoId: String?
    let playlistId: String?
    let playlistSetVideoId: String?
    let params: String?
    let index: Int?
}

struct MuzzaListeningPlay: Encodable {
    let eventID: String
    let item: MuzzaLiveItem
    let playlistID: String?
    let playedAt: Double
    let playTime: Int64
}

struct MuzzaRankedListeningItem: Decodable {
    let item: MuzzaLiveItem
    let count: Int
}

struct MuzzaRankedListeningArtist: Decodable {
    let artist: MuzzaArtistMetadata
    let count: Int
    let fallbackThumbnail: String?
}

struct MuzzaListeningStatistics: Decodable {
    let tracks: [MuzzaRankedListeningItem]
    let albums: [MuzzaRankedListeningItem]
    let artists: [MuzzaRankedListeningArtist]
    let playlists: [String: Int]
}

struct MuzzaLiveResponse: Decodable {
    let sections: [MuzzaLiveSection]
    let items: [MuzzaLiveItem]
    let collection: MuzzaLiveItem?
    let playlists: [MuzzaLiveItem]
    let albums: [MuzzaLiveItem]
    let artists: [MuzzaLiveItem]
    let downloads: [MuzzaLiveItem]
    let librarySongs: [MuzzaLiveItem]?
    let recent: [MuzzaLiveItem]
    let chips: [MuzzaHomeChip]
    let continuation: String?
    let relatedContinuation: String?
    let audioUrl: String?
    let headers: [String: String]
    let contentLength: Int64?
    let lyrics: String?
    let account: MuzzaAccountProfile?
    let radioEndpoint: MuzzaRadioEndpoint?
    let loudnessDb: Double?
    let perceptualLoudnessDb: Double?
    let currentIndex: Int?
    let errorCode: String?
    let error: String?
    let cachedAt: Int64?
    let hydratedCount: Int?
    let listeningStatistics: MuzzaListeningStatistics?
    let recentPlayedAt: [String: Double]?
    let suggestionsError: String?
}

enum MuzzaAPIError: LocalizedError {
    case invalidResponse(Error)
    case requestFailed(String)
    case invalidAudioURL
    case duplicateSong
    case playlistDuplicateCheckUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidResponse(let error):
            return String.localizedStringWithFormat(NSLocalizedString("Could not read the response: %@", comment: ""), error.localizedDescription)
        case .requestFailed(let message):
            return NSLocalizedString(message, comment: "")
        case .invalidAudioURL:
            return NSLocalizedString("YouTube did not return a valid audio URL.", comment: "")
        case .duplicateSong:
            return NSLocalizedString("This song is already in the playlist.", comment: "")
        case .playlistDuplicateCheckUnavailable:
            return NSLocalizedString("Could not check the complete original playlist for duplicates.", comment: "")
        }
    }
}

@MainActor
enum MuzzaAPI {
    private static func request(
        _ start: (@escaping (String) -> Void) -> Void
    ) async throws -> MuzzaLiveResponse {
        let raw = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            start { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        let response: MuzzaLiveResponse
        do {
            response = try JSONDecoder().decode(MuzzaLiveResponse.self, from: Data(raw.utf8))
        } catch {
            throw MuzzaAPIError.invalidResponse(error)
        }
        if response.errorCode == "duplicate_song" {
            throw MuzzaAPIError.duplicateSong
        }
        if let message = response.error, !message.isEmpty {
            throw MuzzaAPIError.requestFailed(message)
        }
        return response
    }

    private static func encode<Value: Encodable>(_ value: Value) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let json = String(data: data, encoding: .utf8) else {
            throw MuzzaAPIError.requestFailed("Could not encode the song.")
        }
        return json
    }

    static func home(hideExplicit: Bool, params: String?, continuation: String?) async throws -> MuzzaLiveResponse {
        try await request {
            IosBridgeKt.fetchIosHome(
                hideExplicit: hideExplicit, params: params, continuation: continuation, completion: $0
            )
        }
    }

    static func explore(hideExplicit: Bool) async throws -> MuzzaLiveResponse {
        try await request { IosBridgeKt.fetchIosExplore(hideExplicit: hideExplicit, completion: $0) }
    }

    static func search(
        query: String, category: String, hideExplicit: Bool, continuation: String?
    ) async throws -> MuzzaLiveResponse {
        try await request {
            IosBridgeKt.searchIosMusic(
                query: query, category: category, hideExplicit: hideExplicit,
                continuation: continuation, completion: $0
            )
        }
    }

    static func cachedCollection(
        _ route: MuzzaCollectionRoute,
        hideExplicit: Bool
    ) async throws -> MuzzaLiveResponse? {
        guard ["album", "playlist"].contains(route.kind) else { return nil }
        let response = try await request {
            IosBridgeKt.fetchIosCachedCollection(
                kind: route.kind, id: route.resourceID, params: route.params,
                hideExplicit: hideExplicit, completion: $0
            )
        }
        return response.cachedAt == nil ? nil : response
    }

    static func collection(
        _ route: MuzzaCollectionRoute,
        hideExplicit: Bool,
        continuation: String? = nil,
        playlistId: String? = nil,
        forceRemote: Bool = false
    ) async throws -> MuzzaLiveResponse {
        if route.kind == "likedPlaylist" {
            return try await request {
                IosLibraryKt.fetchIosLikedPlaylist(hideExplicit: hideExplicit, completion: $0)
            }
        }
        if route.kind == "localPlaylist" {
            return try await request {
                IosLibraryKt.fetchIosLocalPlaylist(id: route.resourceID, hideExplicit: hideExplicit, completion: $0)
            }
        }
        if continuation == nil, !forceRemote,
           let cached = try await cachedCollection(route, hideExplicit: hideExplicit) {
            return cached
        }
        return try await request {
            IosBridgeKt.fetchIosCollection(
                kind: route.kind, id: route.resourceID, params: route.params, hideExplicit: hideExplicit,
                continuation: continuation, playlistId: playlistId, completion: $0
            )
        }
    }

    static func audio(for item: MuzzaLiveItem) async throws -> MuzzaLiveResponse {
        let quality = UserDefaults.standard.string(forKey: "muzza.audioQuality") ?? "auto"
        return try await request {
            IosPlaybackResolverKt.fetchIosPlayerUrl(
                videoId: item.id, isExplicit: item.explicit ?? false, quality: quality, completion: $0
            )
        }
    }

    static func radio(
        endpoint: MuzzaRadioEndpoint, continuation: String?, hideExplicit: Bool
    ) async throws -> MuzzaLiveResponse {
        let data = try JSONEncoder().encode(endpoint)
        guard let json = String(data: data, encoding: .utf8) else {
            throw MuzzaAPIError.requestFailed("Could not encode the radio endpoint.")
        }
        return try await request {
            IosBridgeKt.fetchIosRadio(
                endpointJson: json, continuation: continuation, hideExplicit: hideExplicit, completion: $0
            )
        }
    }

    static func likedPlaylistRadioEndpoint() async throws -> MuzzaRadioEndpoint {
        let response = try await request { IosLibraryKt.fetchIosLikedPlaylistRadio(completion: $0) }
        guard let endpoint = response.radioEndpoint else {
            throw MuzzaAPIError.requestFailed("YouTube did not provide a radio endpoint for this playlist.")
        }
        return endpoint
    }

    static func lyrics(for item: MuzzaLiveItem, duration: Double) async throws -> String {
        let json = try encode(item)
        let seconds = duration.isFinite && duration > 0 ? Int32(min(duration, Double(Int32.max))) : 0
        let response = try await request {
            IosLyricsKt.fetchIosLyrics(json: json, durationSeconds: seconds, completion: $0)
        }
        guard let lyrics = response.lyrics, !lyrics.isEmpty else {
            throw MuzzaAPIError.requestFailed("No synchronized lyrics were found.")
        }
        return lyrics
    }

    static func setManualLyrics(id: String, text: String, replaceExisting: Bool) async throws {
        _ = try await request {
            IosLyricsKt.setIosManualLyrics(id: id, text: text, replaceExisting: replaceExisting, completion: $0)
        }
    }

    static func library() async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.fetchIosLibrary(completion: $0) }
    }

    static func libraryFilterSnapshot(hideExplicit: Bool) async throws -> MuzzaLibraryFilterSnapshot {
        let response = try await request {
            IosLibraryKt.fetchIosLibraryFilters(hideExplicit: hideExplicit, completion: $0)
        }
        let error = MuzzaAPIError.requestFailed(NSLocalizedString("Could not read the library filters.", comment: ""))
        guard let artistsSection = response.sections.first(where: { $0.sourceKey == "library-artists" }),
              let likedSection = response.sections.first(where: { $0.sourceKey == "liked-playlists" }),
              let localSection = response.sections.first(where: { $0.sourceKey == "local-playlists" }) else {
            throw error
        }
        let artists = try artistsSection.items.map { item -> MuzzaLibraryArtist in
            guard let count = item.songCountText.flatMap({ Int($0) }), count >= 0 else { throw error }
            return MuzzaLibraryArtist(item: item, songCount: count)
        }
        return MuzzaLibraryFilterSnapshot(
            artists: artists,
            likedPlaylists: Set(likedSection.items.map(\.libraryPlaylistIdentity)),
            localPlaylists: Set(localSection.items.map(\.libraryPlaylistIdentity))
        )
    }

    static func history() async throws -> [MuzzaLiveItem] {
        try await request { IosLibraryKt.fetchIosHistory(completion: $0) }.recent
    }

    static func recentActivity(hideExplicit: Bool) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.fetchIosRecentActivity(hideExplicit: hideExplicit, completion: $0) }
    }

    static func similar(hideExplicit: Bool) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.fetchIosSimilar(hideExplicit: hideExplicit, completion: $0) }
    }

    static func quickPicks(hideExplicit: Bool) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.fetchIosQuickPicks(hideExplicit: hideExplicit, completion: $0) }
    }

    static func forgottenFavorites(hideExplicit: Bool) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.fetchIosForgottenFavorites(hideExplicit: hideExplicit, completion: $0) }
    }

    static func dailyDiscover(hideExplicit: Bool) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.fetchIosDailyDiscover(hideExplicit: hideExplicit, completion: $0) }
    }

    static func communityPlaylists(hideExplicit: Bool) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.fetchIosCommunityPlaylists(hideExplicit: hideExplicit, completion: $0) }
    }

    static func searchSuggestions(query: String, hideExplicit: Bool) async throws -> MuzzaLiveResponse {
        let response = try await request {
            IosLibraryKt.fetchIosSearchSuggestions(query: query, hideExplicit: hideExplicit, completion: $0)
        }
        if response.errorCode == "search_suggestions_cancelled" { throw CancellationError() }
        return response
    }

    static func addSearchHistory(_ query: String) async {
        _ = try? await request { IosLibraryKt.addIosSearchHistory(query: query, completion: $0) }
    }

    static func addSearchHistoryChecked(_ query: String) async throws {
        _ = try await request { IosLibraryKt.addIosSearchHistory(query: query, completion: $0) }
    }

    static func deleteSearchHistory(id: String) async {
        _ = try? await request { IosLibraryKt.deleteIosSearchHistory(id: id, completion: $0) }
    }

    static func deleteSearchHistoryChecked(id: String) async throws {
        _ = try await request { IosLibraryKt.deleteIosSearchHistory(id: id, completion: $0) }
    }

    static func topSongs() async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.fetchIosTopPlaylist(completion: $0) }
    }

    static func syncRemoteLikes() async throws -> MuzzaLiveResponse {
        try await request { IosSyncUtilsKt.syncIosLikedPlaylist(completion: $0) }
    }

    static func syncRemoteCollections() async throws -> MuzzaLiveResponse {
        try await request { IosSyncUtilsKt.syncIosCollections(completion: $0) }
    }

    static func hydrateLibrary() async throws -> MuzzaLiveResponse {
        try await request { IosSyncUtilsKt.hydrateIosLibrary(completion: $0) }
    }

    static func validateAccount(cookie: String, visitorData: String?) async throws -> MuzzaAccountProfile {
        let response = try await request {
            IosAccountKt.validateIosAccount(cookie: cookie, visitorData: visitorData, completion: $0)
        }
        guard let account = response.account else {
            throw MuzzaAPIError.requestFailed("YouTube did not confirm the account.")
        }
        return account
    }

    static func activateAccount(cookie: String, visitorData: String?, cacheScope: String) async throws {
        _ = try await request {
            IosAccountKt.activateIosAccount(
                cookie: cookie, visitorData: visitorData, cacheScope: cacheScope, completion: $0
            )
        }
    }

    static func clearAccount() async throws {
        _ = try await request { IosAccountKt.clearIosAccount(completion: $0) }
    }

    static func importLikes(_ json: String) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.importIosLikes(json: json, completion: $0) }
    }

    static func setLiked(_ item: MuzzaLiveItem, liked: Bool) async throws -> MuzzaLiveResponse {
        let json = try encode(item)
        let sync = UserDefaults.standard.object(forKey: "muzza.syncLikes") as? Bool ?? true
        return try await request {
            IosLibraryKt.setIosSongLiked(json: json, liked: liked, syncRemote: sync, completion: $0)
        }
    }

    static func setSongInLibrary(_ item: MuzzaLiveItem, saved: Bool) async throws -> MuzzaLiveResponse {
        let json = try encode(item)
        return try await request {
            IosLibraryKt.setIosSongInLibrary(json: json, saved: saved, completion: $0)
        }
    }

    static func setSongsInLibrary(_ items: [MuzzaLiveItem], saved: Bool) async throws -> MuzzaLiveResponse {
        let json = try encode(items)
        return try await request {
            IosLibraryKt.setIosSongsInLibrary(json: json, saved: saved, completion: $0)
        }
    }

    static func setSaved(_ item: MuzzaLiveItem, saved: Bool) async throws -> MuzzaLiveResponse {
        let json = try encode(item)
        return try await request { IosLibraryKt.setIosCollectionSaved(json: json, saved: saved, completion: $0) }
    }

    static func migrateListeningHistory(events: String, recent: String) async throws {
        _ = try await request {
            IosLibraryKt.migrateIosListeningHistory(eventsJson: events, recentJson: recent, completion: $0)
        }
    }

    static func listeningStatistics(withinDays days: Int?) async throws -> MuzzaListeningStatistics {
        let cutoff = days.map { Date().addingTimeInterval(-Double($0) * 86_400).timeIntervalSinceReferenceDate }
        let response = try await request {
            IosLibraryKt.fetchIosListeningStatistics(cutoff: cutoff ?? 0, allTime: cutoff == nil, completion: $0)
        }
        guard let statistics = response.listeningStatistics else {
            throw MuzzaAPIError.requestFailed("Could not read listening statistics.")
        }
        return statistics
    }

    static func recentPlayedAt() async throws -> [String: Double] {
        let response = try await request { IosLibraryKt.fetchIosRecentPlayedAt(completion: $0) }
        guard let timestamps = response.recentPlayedAt else {
            throw MuzzaAPIError.requestFailed("Could not read recent listening timestamps.")
        }
        return timestamps
    }

    static func restoreRecentPlayedAt(_ timestamps: [String: Double]) async throws {
        let json = try encode(timestamps)
        _ = try await request { IosLibraryKt.restoreIosRecentPlayedAt(json: json, completion: $0) }
    }

    static func recordPlay(_ play: MuzzaListeningPlay) async throws -> MuzzaLiveResponse {
        let json = try encode(play)
        return try await request { IosLibraryKt.recordIosPlay(json: json, completion: $0) }
    }

    static func clearHistory() async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.clearIosHistory(completion: $0) }
    }

    static func downloadInfo(id: String) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.fetchIosDownload(id: id, completion: $0) }
    }

    static func markDownloaded(_ item: MuzzaLiveItem, filename: String) async throws -> MuzzaLiveResponse {
        let json = try encode(item)
        return try await request { IosLibraryKt.markIosDownload(json: json, filename: filename, completion: $0) }
    }

    static func clearDownload(id: String) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.clearIosDownload(id: id, completion: $0) }
    }

    static func createPlaylist(_ name: String, syncToYouTube: Bool) async throws -> MuzzaLiveResponse {
        try await request {
            IosLibraryKt.createIosPlaylist(name: name, syncToYouTube: syncToYouTube, completion: $0)
        }
    }

    static func renamePlaylist(_ playlist: MuzzaLiveItem, name: String) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.renameIosPlaylist(id: playlist.id, name: name, completion: $0) }
    }

    static func reorderPlaylist(_ playlist: MuzzaLiveItem, items: [MuzzaLiveItem]) async throws -> MuzzaLiveResponse {
        let ids = try items.map { item -> Int64 in
            guard let id = item.entryId else {
                throw MuzzaAPIError.requestFailed("The playlist entry is missing its identifier.")
            }
            return id
        }
        let data = try JSONEncoder().encode(ids)
        guard let json = String(data: data, encoding: .utf8) else {
            throw MuzzaAPIError.requestFailed("Could not encode the playlist order.")
        }
        return try await request {
            IosLibraryKt.reorderIosPlaylist(id: playlist.id, entriesJson: json, completion: $0)
        }
    }

    static func add(
        _ item: MuzzaLiveItem, to playlist: MuzzaLiveItem, allowDuplicate: Bool
    ) async throws -> MuzzaLiveResponse {
        let json = try encode(item)
        return try await request {
            IosLibraryKt.addIosSongToPlaylist(
                id: playlist.id, json: json, allowDuplicate: allowDuplicate, completion: $0
            )
        }
    }

    static func remove(_ item: MuzzaLiveItem, from playlist: MuzzaLiveItem) async throws -> MuzzaLiveResponse {
        guard let entryId = item.entryId else {
            throw MuzzaAPIError.requestFailed("The playlist entry is missing its identifier.")
        }
        return try await request {
            IosLibraryKt.removeIosSongFromPlaylist(id: playlist.id, entryId: entryId, completion: $0)
        }
    }

    static func deletePlaylist(_ playlist: MuzzaLiveItem) async throws -> MuzzaLiveResponse {
        try await request { IosLibraryKt.deleteIosPlaylist(id: playlist.id, completion: $0) }
    }
}

@MainActor
enum MuzzaAudioCache {
    private struct Entry: Codable {
        var item: MuzzaLiveItem
        var size: Int64
        var lastUsed: Double
    }

    private static let indexKey = "muzza.audioCache.index"
    private static var inFlight = Set<String>()
    static let didChange = Notification.Name("muzza.audioCache.didChange")

    static var limitBytes: Int64 {
        let mb = UserDefaults.standard.object(forKey: "muzza.audioCacheMB") as? Int ?? 512
        return Int64(max(0, mb)) * 1_024 * 1_024
    }

    private static var directory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MuzzaAudio", isDirectory: true)
    }

    private static func fileURL(_ id: String) -> URL? {
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !safe.isEmpty, safe == id else { return nil }
        return directory?.appendingPathComponent(safe + ".m4a")
    }

    private static var index: [String: Entry] {
        get {
            guard let data = UserDefaults.standard.data(forKey: indexKey),
                  let value = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
            return value
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: indexKey) }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static var items: [MuzzaLiveItem] {
        index.values.sorted { $0.lastUsed > $1.lastUsed }.map(\.item)
    }

    static var totalSize: Int64 {
        index.reduce(into: Int64(0)) { total, entry in
            guard let url = fileURL(entry.key),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = (attributes[.size] as? NSNumber)?.int64Value,
                  MuzzaMediaRules.isValidCachedFile(indexedSize: entry.value.size, fileSize: size) else {
                return
            }
            total += size
        }
    }

    static func cachedURL(for id: String, updatingLastUsed: Bool = true) -> URL? {
        guard var entry = index[id], let url = fileURL(id) else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else {
            forgetStaleEntry(id)
            return nil
        }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard MuzzaMediaRules.isValidCachedFile(indexedSize: entry.size, fileSize: size) else {
                forgetStaleEntry(id)
                return nil
            }
        } catch {
            forgetStaleEntry(id)
            return nil
        }
        if updatingLastUsed {
            entry.lastUsed = Date().timeIntervalSince1970
            index[id] = entry
        }
        return url
    }

    private static func forgetStaleEntry(_ id: String) {
        if let url = fileURL(id) {
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            } catch {
            }
        }
        var value = index
        value[id] = nil
        index = value
    }

    static func clear() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        index = [:]
    }

    static func remove(id: String) {
        if let url = fileURL(id) { try? FileManager.default.removeItem(at: url) }
        var value = index
        value[id] = nil
        index = value
    }

    static func store(_ item: MuzzaLiveItem, url: URL, headers: [String: String], expectedLength: Int64?) {
        let limit = limitBytes
        guard limit > 0, item.kind == "song", index[item.id] == nil, !inFlight.contains(item.id),
              MuzzaResourceLoader.isAllowed(url), !headers.keys.contains(where: { $0.lowercased() == "range" }),
              let destination = fileURL(item.id), let directory else { return }
        let hasRange = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.contains(where: { $0.name.lowercased() == "range" }) == true
        if hasRange && (expectedLength ?? 0) <= 0 { return }
        inFlight.insert(item.id)
        Task.detached(priority: .utility) {
            var size: Int64 = 0
            do {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.httpShouldSetCookies = false
                configuration.urlCache = nil
                let session = URLSession(configuration: configuration, delegate: MuzzaDownloadDelegate(), delegateQueue: nil)
                defer { session.finishTasksAndInvalidate() }
                var request = URLRequest(url: url)
                for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                let (temporary, response) = try await session.download(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw MuzzaDownloadError.invalidResponse }
                let attributes = try FileManager.default.attributesOfItem(atPath: temporary.path)
                size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                if size <= 0 || (response.expectedContentLength > 0 && size != response.expectedContentLength)
                    || (expectedLength ?? 0) > 0 && size != expectedLength {
                    throw MuzzaDownloadError.incompleteFile
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temporary, to: destination)
            } catch {
                await MainActor.run { _ = inFlight.remove(item.id) }
                return
            }
            await MainActor.run {
                inFlight.remove(item.id)
                var value = index
                value[item.id] = Entry(item: item, size: size, lastUsed: Date().timeIntervalSince1970)
                var total = value.values.reduce(0) { $0 + $1.size }
                for (id, entry) in value.sorted(by: { $0.value.lastUsed < $1.value.lastUsed }) where total > limit {
                    if id == item.id { continue }
                    if let url = fileURL(id) { try? FileManager.default.removeItem(at: url) }
                    value[id] = nil
                    total -= entry.size
                }
                index = value
            }
        }
    }
}

// Songs the user imported from Files; backs the "Local" auto playlist like Android's on-device songs.
@MainActor
enum MuzzaLocalLibrary {
    private static let indexKey = "muzza.local.index"
    static let didChange = Notification.Name("muzza.local.didChange")

    static var items: [MuzzaLiveItem] {
        get {
            guard let data = UserDefaults.standard.data(forKey: indexKey),
                  let value = try? JSONDecoder().decode([MuzzaLiveItem].self, from: data) else { return [] }
            return value
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: indexKey) }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static func isLocal(_ item: MuzzaLiveItem) -> Bool { item.id.hasPrefix("local:") }

    private static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Muzza", isDirectory: true)
            .appendingPathComponent("Local", isDirectory: true)
    }

    static func fileURL(for id: String) -> URL? {
        guard id.hasPrefix("local:"), let directory,
              let name = (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?
                .first(where: { $0.hasPrefix(String(id.dropFirst(6)) + ".") }) else { return nil }
        return directory.appendingPathComponent(name)
    }

    static func importFiles(_ urls: [URL]) async -> Int {
        guard let directory else { return 0 }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var added = items
        var count = 0
        for source in urls {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let uuid = UUID().uuidString.lowercased()
            let ext = source.pathExtension.isEmpty ? "m4a" : source.pathExtension.lowercased()
            let destination = directory.appendingPathComponent("\(uuid).\(ext)")
            do { try FileManager.default.copyItem(at: source, to: destination) } catch { continue }
            let asset = AVURLAsset(url: destination)
            guard (try? await asset.load(.isPlayable)) == true else {
                try? FileManager.default.removeItem(at: destination)
                continue
            }
            let metadata = (try? await asset.load(.commonMetadata)) ?? []
            func text(_ identifier: AVMetadataIdentifier) async -> String? {
                guard let entry = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first else {
                    return nil
                }
                return try? await entry.load(.stringValue)
            }
            let title = await text(.commonIdentifierTitle) ?? source.deletingPathExtension().lastPathComponent
            let artist = await text(.commonIdentifierArtist) ?? ""
            let seconds = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0
            added.insert(
                MuzzaLiveItem(
                    id: "local:\(uuid)", title: title, subtitle: artist.isEmpty ? "Local" : artist, thumbnail: "",
                    kind: "song", params: nil, explicit: false,
                    duration: seconds.isFinite && seconds > 0 ? Int(seconds) : nil,
                    entryId: nil, downloadPath: nil, remoteLiked: nil
                ),
                at: 0
            )
            count += 1
        }
        items = added
        return count
    }

    static func remove(id: String) {
        if let url = fileURL(for: id) { try? FileManager.default.removeItem(at: url) }
        items = items.filter { $0.id != id }
    }
}
