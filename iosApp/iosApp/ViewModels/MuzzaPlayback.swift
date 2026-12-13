import AVFoundation
import Foundation
import MediaPlayer
import SwiftUI
import UIKit

private struct MuzzaSilenceRange {
    let start: Double
    let end: Double
}

struct MuzzaCoverPalette: Equatable, Sendable {
    let seedHex: String
    let secondaryHex: String
}

private struct MuzzaDecodedArtwork: @unchecked Sendable {
    let image: UIImage
    let palette: MuzzaCoverPalette?
}

private struct MuzzaArtworkRGB: Sendable {
    let red: Double
    let green: Double
    let blue: Double

    var brightness: Double { max(red, green, blue) }

    var saturation: Double {
        let minimum = min(red, green, blue)
        return brightness == 0 ? 0 : (brightness - minimum) / brightness
    }

    var hue: Double {
        let minimum = min(red, green, blue)
        let delta = brightness - minimum
        guard delta > 0 else { return 0 }
        let value: Double
        if brightness == red {
            value = (green - blue) / delta
        } else if brightness == green {
            value = 2 + (blue - red) / delta
        } else {
            value = 4 + (red - green) / delta
        }
        return (value / 6).truncatingRemainder(dividingBy: 1) + (value < 0 ? 1 : 0)
    }

    var hex: String {
        String(
            format: "%02X%02X%02X",
            Int((red * 255).rounded()),
            Int((green * 255).rounded()),
            Int((blue * 255).rounded())
        )
    }
}

private struct MuzzaArtworkSwatch {
    var count = 0
    var red = 0
    var green = 0
    var blue = 0

    mutating func add(red: Int, green: Int, blue: Int) {
        count += 1
        self.red += red
        self.green += green
        self.blue += blue
    }

    var color: MuzzaArtworkRGB {
        MuzzaArtworkRGB(
            red: Double(red) / Double(count * 255),
            green: Double(green) / Double(count * 255),
            blue: Double(blue) / Double(count * 255)
        )
    }

    var score: Double {
        Double(count) * (0.25 + color.saturation * 1.6)
    }
}

// Decodes a local/cached audio file and returns silent ranges of at least 2 seconds
// (peak below the same threshold Android's SilenceSkippingAudioProcessor uses).
private func muzzaComputeSilenceRanges(url: URL) -> [MuzzaSilenceRange] {
    guard let file = try? AVAudioFile(forReading: url),
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else { return [] }
    let sampleRate = file.processingFormat.sampleRate
    let channels = max(1, Int(file.processingFormat.channelCount))
    var ranges: [MuzzaSilenceRange] = []
    var silentStartFrame: Int64?
    var framePosition: Int64 = 0
    while true {
        buffer.frameLength = 0
        guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0 else { break }
        let frames = Int(buffer.frameLength)
        var peak: Float = 0
        if let channelData = buffer.floatChannelData {
            for channel in 0..<channels {
                let samples = channelData[channel]
                for index in 0..<frames {
                    let value = abs(samples[index])
                    if value > peak { peak = value }
                }
            }
        }
        if peak < 0.01 {
            if silentStartFrame == nil { silentStartFrame = framePosition }
        } else if let startFrame = silentStartFrame {
            let start = Double(startFrame) / sampleRate
            let end = Double(framePosition) / sampleRate
            if end - start >= 2 { ranges.append(MuzzaSilenceRange(start: start, end: end)) }
            silentStartFrame = nil
        }
        framePosition += Int64(frames)
    }
    if let startFrame = silentStartFrame {
        let start = Double(startFrame) / sampleRate
        let end = Double(framePosition) / sampleRate
        if end - start >= 2 { ranges.append(MuzzaSilenceRange(start: start, end: end)) }
    }
    return ranges
}

struct MuzzaSavedQueue: Codable {
    let items: [MuzzaLiveItem]
    let title: String?
    let index: Int
    let tokens: [UUID]?
    let originalItems: [MuzzaLiveItem]?
    let originalTokens: [UUID]?
    let shuffled: Bool?
    let radioEndpoint: MuzzaRadioEndpoint?
    let radioContinuation: String?
}

private struct MuzzaBackupSnapshot: Codable {
    let formatVersion: Int
    let queue: MuzzaSavedQueue?
    let preferences: [String: String]
    let liked: [MuzzaLiveItem]
    let playlists: [MuzzaLiveItem]
    let albums: [MuzzaLiveItem]
    let artists: [MuzzaLiveItem]
    let downloads: [MuzzaLiveItem]
    let recent: [MuzzaLiveItem]
    let recentPlayedAt: [String: Double]
}

private struct MuzzaPlayEvent: Codable {
    let item: MuzzaLiveItem
    let playlistID: String?
    let playedAt: Date
}

struct MuzzaQueueEntry: Identifiable {
    let id: UUID
    let item: MuzzaLiveItem
    let index: Int
}

@MainActor
final class MuzzaPlaybackProgress: ObservableObject {
    @Published private(set) var position = 0.0
    @Published private(set) var duration = 0.0

    func update(position: Double, duration: Double) {
        self.position = position
        self.duration = duration
    }
}

@MainActor
final class MuzzaPlayback: ObservableObject {
    private struct PreparedAudioAsset {
        let asset: AVURLAsset
        let loader: MuzzaResourceLoader?
        var loudnessDb: Double? = nil
    }

    @Published private(set) var current: MuzzaLiveItem?
    @Published private(set) var coverPalette: MuzzaCoverPalette?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoadingAudio = false
    let progress = MuzzaPlaybackProgress()
    var position: Double { progress.position }
    var duration: Double { progress.duration }
    @Published private(set) var volume = 1.0
    private var currentLoudnessDb: Double?
    private var prefetchedLoudnessDb: Double?
    private var silenceRangesBySong: [String: [MuzzaSilenceRange]] = [:]
    private var silenceComputationInFlight: Set<String> = []
    @Published private(set) var playbackRate = 1.0
    @Published private(set) var queue: [MuzzaLiveItem] = []
    @Published private(set) var queueTitle: String?
    @Published private(set) var queueIndex = 0
    @Published private(set) var isShuffling = false
    @Published private(set) var repeatMode: MuzzaRepeatMode = .off
    @Published private(set) var isLoadingRadio = false
    @Published private(set) var hasRadioContinuation = false
    @Published private(set) var sleepTimerActive = false
    @Published private(set) var sleepTimerRemaining = 0.0
    @Published private(set) var liked: [MuzzaLiveItem] = []
    @Published private(set) var playlists: [MuzzaLiveItem] = []
    @Published private(set) var albums: [MuzzaLiveItem] = []
    @Published private(set) var artists: [MuzzaLiveItem] = []
    @Published private(set) var downloads: [MuzzaLiveItem] = []
    @Published private(set) var cachedSongs: [MuzzaLiveItem] = MuzzaAudioCache.items
    @Published private(set) var localSongs: [MuzzaLiveItem] = MuzzaLocalLibrary.items
    @Published private(set) var downloading: Set<String> = []
    @Published private var likeOverrides: [String: Bool] = [:]
    @Published private var hasSignedInAccount = false
    @Published private(set) var recent: [MuzzaLiveItem] = []
    @Published private(set) var isLibraryLoading = false
    @Published private(set) var isLibraryBusy = false
    @Published private(set) var isLoadingCollection = false
    @Published private(set) var libraryLoaded = false
    @Published private(set) var libraryChangeToken = 0
    @Published var libraryError: String?
    @Published var message: String?
    @Published var importedM3USongs: [MuzzaLiveItem] = []
    @Published var showImportPlaylistDialog = false

    private let primaryPlayer = AVPlayer()
    private let secondaryPlayer = AVPlayer()
    private var usesSecondaryPlayer = false
    private var player: AVPlayer { usesSecondaryPlayer ? secondaryPlayer : primaryPlayer }
    private var standbyPlayer: AVPlayer { usesSecondaryPlayer ? primaryPlayer : secondaryPlayer }
    private var playbackTask: Task<Void, Never>?
    private var radioTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var crossfadeTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var sleepAtTrackEnd = false
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    private var playbackID = UUID()
    private var recordedPlaybackID: UUID?
    private var finishedPlaybackID: UUID?
    private var queueTokens: [UUID] = []
    private var originalQueue: [MuzzaLiveItem] = []
    private var originalTokens: [UUID] = []
    private var queueIdentity = UUID()
    private var queueRevision = 0 {
        didSet {
            guard queueRevision != oldValue else { return }
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.cancelCrossfade(resetIncoming: true)
                self?.prefetchNextTrack()
            }
        }
    }
    private var radioEndpoint: MuzzaRadioEndpoint?
    private var radioContinuation: String?
    private var pendingRadioAdvance: UUID?
    private var radioRequestID = UUID()
    private var libraryRevision = 0
    private var recentRevision = 0
    private var recentPlayedAt: [String: Date] = [:]
    @Published private var playEvents: [MuzzaPlayEvent] = []
    private var resourceLoader: MuzzaResourceLoader?
    private var itemObservation: NSKeyValueObservation?
    private var playerObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private weak var timeObserverPlayer: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var audioRouteObserver: NSObjectProtocol?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private static let nowPlayingArtworkCache = NSCache<NSString, UIImage>()
    private static let playEventsKey = "muzza.playEvents"
    private var nowPlayingArtworkTask: Task<Void, Never>?
    private var coverPaletteTask: Task<Void, Never>?
    private var nowPlayingArtworkKey: String?
    private var loadedNowPlayingArtworkKey: String?
    private var nowPlayingArtworkImage: UIImage?
    private var coverPaletteArtworkKey: String?
    private var prefetchedTrackID: String?
    private var prefetchedQueueRevision = -1
    private var prefetchedResourceLoader: MuzzaResourceLoader?
    private var isCrossfading = false

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.playEventsKey),
           let events = try? JSONDecoder().decode([MuzzaPlayEvent].self, from: data) {
            playEvents = events
        }
        NotificationCenter.default.addObserver(forName: MuzzaLocalLibrary.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.localSongs = MuzzaLocalLibrary.items }
        }
        NotificationCenter.default.addObserver(forName: MuzzaAudioCache.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.cachedSongs = MuzzaAudioCache.items }
        }
        isShuffling = UserDefaults.standard.bool(forKey: "muzza.shuffle")
        if let savedRate = UserDefaults.standard.object(forKey: "muzza.playbackRate") as? Double,
           savedRate >= 0.5, savedRate <= 2.0 {
            playbackRate = savedRate
        }
        if let savedMode = UserDefaults.standard.string(forKey: "muzza.repeatMode") {
            if let mode = MuzzaRepeatMode(rawValue: savedMode) {
                repeatMode = mode
            } else {
                message = "The saved repeat setting is invalid."
            }
        }
        restoreQueue()
        if let data = UserDefaults.standard.data(forKey: "muzza.recentPlayedAt"),
           let stored = try? JSONDecoder().decode([String: Double].self, from: data) {
            recentPlayedAt = stored.reduce(into: [:]) { result, entry in
                result[entry.key] = Date(timeIntervalSince1970: entry.value)
            }
        }
        observePlayer()
        configureAudioRouteObserver()
        configureRemoteCommands()
        Task { await refreshLibrary() }
    }

    deinit {
        playbackTask?.cancel()
        radioTask?.cancel()
        crossfadeTask?.cancel()
        prefetchTask?.cancel()
        for task in downloadTasks.values { task.cancel() }
        if let timeObserver, let timeObserverPlayer { timeObserverPlayer.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        if let audioRouteObserver { NotificationCenter.default.removeObserver(audioRouteObserver) }
        for (command, target) in remoteTargets { command.removeTarget(target) }
        resourceLoader?.invalidate()
        prefetchedResourceLoader?.invalidate()
    }

    func isLiked(_ item: MuzzaLiveItem) -> Bool {
        if let override = likeOverrides[item.id] { return override }
        if liked.contains(where: { $0.id == item.id }) { return true }
        let sync = UserDefaults.standard.object(forKey: "muzza.syncLikes") as? Bool ?? true
        return sync && hasSignedInAccount && item.remoteLiked == true
    }

    func isSaved(_ item: MuzzaLiveItem) -> Bool {
        switch item.kind {
        case "album": return albums.contains { $0.id == item.id }
        case "artist": return artists.contains { $0.id == item.id }
        case "playlist": return playlists.contains { $0.kind == "playlist" && $0.id == item.id }
        default: return false
        }
    }

    func isLikedOrSaved(_ item: MuzzaLiveItem) -> Bool {
        if item.kind == "song" { return isLiked(item) }
        return isSaved(item)
    }

    func isDownloaded(_ item: MuzzaLiveItem) -> Bool {
        downloads.contains { $0.id == item.id }
    }

    var canSyncPlaylists: Bool { hasSignedInAccount }

    var isAutoplayEnabled: Bool { radioEndpoint != nil || hasRadioContinuation || isLoadingRadio }

    var queueEntries: [MuzzaQueueEntry] {
        zip(queueTokens, queue).enumerated().map { index, entry in
            MuzzaQueueEntry(id: entry.0, item: entry.1, index: index)
        }
    }

    var canAdvance: Bool {
        guard !queue.isEmpty else { return false }
        return MuzzaQueueRules.nextIndex(
            current: queueIndex, count: queue.count, repeatMode: repeatMode, automatic: false
        ) != nil || hasRadioContinuation || isLoadingRadio
    }

    func refreshLibrary(forceRemoteSync: Bool = false) async {
        guard !isLibraryLoading else { return }
        isLibraryLoading = true
        libraryError = nil
        libraryRevision += 1
        let revision = libraryRevision
        let recentAtStart = recentRevision
        defer { isLibraryLoading = false }
        do {
            let response: MuzzaLiveResponse
            if let legacy = UserDefaults.standard.data(forKey: "muzza.liked") {
                guard let json = String(data: legacy, encoding: .utf8) else {
                    throw MuzzaAPIError.requestFailed("Could not read the previous liked songs.")
                }
                response = try await MuzzaAPI.importLikes(json)
                UserDefaults.standard.removeObject(forKey: "muzza.liked")
            } else {
                response = try await MuzzaAPI.library()
            }
            if revision == libraryRevision {
                applyLibrary(response, includeRecent: recentAtStart == recentRevision)
            }
            libraryLoaded = true
            var syncedResponse: MuzzaLiveResponse?
            let syncLikes = hasSignedInAccount
                && (UserDefaults.standard.object(forKey: "muzza.syncLikes") as? Bool ?? true)
                && shouldSyncRemoteLibrary(key: "muzza.lastRemoteLikesSync", force: forceRemoteSync)
            if syncLikes {
                do {
                    syncedResponse = try await MuzzaAPI.syncRemoteLikes()
                    UserDefaults.standard.set(Date(), forKey: "muzza.lastRemoteLikesSync")
                } catch {
                    // Keep the locally cached library available if remote likes cannot be reached.
                }
            }
            if hasSignedInAccount {
                if shouldSyncRemoteLibrary(key: "muzza.lastRemoteCollectionsSync", force: forceRemoteSync) {
                    do {
                        syncedResponse = try await MuzzaAPI.syncRemoteCollections()
                        UserDefaults.standard.set(Date(), forKey: "muzza.lastRemoteCollectionsSync")
                    } catch {
                        if revision == libraryRevision {
                            libraryError = error.localizedDescription
                        }
                    }
                }
            }
            if revision == libraryRevision, let syncedResponse {
                applyLibrary(syncedResponse, includeRecent: recentAtStart == recentRevision)
            }
        } catch {
            libraryError = error.localizedDescription
        }
    }

    func toggleLike(_ item: MuzzaLiveItem) {
        guard libraryLoaded, !isLibraryBusy else { return }
        let isSong = item.kind == "song"
        let next = !isLikedOrSaved(item)
        Task {
            if await changeLibrary({
                if isSong {
                    try await MuzzaAPI.setLiked(item, liked: next)
                } else {
                    try await MuzzaAPI.setSaved(item, saved: next)
                }
            }) {
                likeOverrides[item.id] = next
            }
        }
    }

    func removeLikes(_ items: [MuzzaLiveItem]) async {
        for item in items {
            _ = await changeLibrary { try await MuzzaAPI.setLiked(item, liked: false) }
        }
    }

    func toggleSaved(_ item: MuzzaLiveItem) {
        guard libraryLoaded, !isLibraryBusy else { return }
        let next = !isSaved(item)
        Task {
            _ = await changeLibrary { try await MuzzaAPI.setSaved(item, saved: next) }
        }
    }

    func clearHistory() async -> Bool {
        let cleared = await changeLibrary { try await MuzzaAPI.clearHistory() }
        if cleared {
            recentPlayedAt.removeAll()
            playEvents.removeAll()
            UserDefaults.standard.removeObject(forKey: "muzza.recentPlayedAt")
            UserDefaults.standard.removeObject(forKey: Self.playEventsKey)
        }
        return cleared
    }

    func statisticsItems(withinDays days: Int?) -> [MuzzaLiveItem] {
        let cutoff = days.map { Date().addingTimeInterval(-Double($0 * 24 * 60 * 60)) }
        return playEvents
            .filter { event in
                if let cutoff = cutoff, event.playedAt < cutoff { return false }
                return true
            }
            .map(\.item)
    }

    func statisticsPlaylistCounts(withinDays days: Int?) -> [String: Int] {
        let cutoff = days.map { Date().addingTimeInterval(-Double($0 * 24 * 60 * 60)) }
        return playEvents.reduce(into: [:]) { counts, event in
            if let cutoff = cutoff, event.playedAt < cutoff { return }
            guard let playlistID = event.playlistID else { return }
            counts[playlistID, default: 0] += 1
        }
    }

    func recentItems(withinDays days: Int?) -> [MuzzaLiveItem] {
        guard let days else { return recent }
        let cutoff = Date().addingTimeInterval(-Double(days * 24 * 60 * 60))
        return recent.filter { item in
            guard let playedAt = recentPlayedAt[item.id] else { return false }
            return playedAt >= cutoff
        }
    }

    func exportBackup() throws -> Data {
        let defaults = UserDefaults.standard
        let preferenceKeys = [
            "muzza.themeMode", "muzza.accentColor", "muzza.pureBlack", "muzza.hideExplicit",
            "muzza.persistentQueue", "muzza.contentLanguage", "muzza.contentCountry",
            "muzza.audioQuality", "muzza.normalizeAudio", "muzza.skipSilence",
            "muzza.autoplayBluetooth", "muzza.autoSkipError", "muzza.pauseListenHistory",
            "muzza.pauseSearchHistory", "muzza.cacheMemoryMB", "muzza.cacheDiskMB",
            "muzza.syncLikes", "muzza.shuffle", "muzza.playbackRate", "muzza.repeatMode",
            "muzza.librarySort"
        ]
        var preferences: [String: String] = [:]
        for key in preferenceKeys {
            if let value = defaults.object(forKey: key) {
                preferences[key] = String(describing: value)
            }
        }
        let savedQueue = queue.isEmpty ? nil : MuzzaSavedQueue(
            items: queue,
            title: queueTitle,
            index: queueIndex,
            tokens: queueTokens,
            originalItems: originalQueue,
            originalTokens: originalTokens,
            shuffled: isShuffling,
            radioEndpoint: radioEndpoint,
            radioContinuation: radioContinuation
        )
        let snapshot = MuzzaBackupSnapshot(
            formatVersion: 1,
            queue: savedQueue,
            preferences: preferences,
            liked: liked,
            playlists: playlists,
            albums: albums,
            artists: artists,
            downloads: downloads,
            recent: recent,
            recentPlayedAt: recentPlayedAt.reduce(into: [:]) { result, entry in
                result[entry.key] = entry.value.timeIntervalSince1970
            }
        )
        return try JSONEncoder().encode(snapshot)
    }

    func importBackup(_ data: Data) async -> Bool {
        do {
            let snapshot = try JSONDecoder().decode(MuzzaBackupSnapshot.self, from: data)
            guard snapshot.formatVersion == 1 else {
                throw MuzzaAPIError.requestFailed("This Muzza backup format is not supported.")
            }
            let defaults = UserDefaults.standard
            for (key, stringValue) in snapshot.preferences {
                if key.hasSuffix("Mode") || key.hasSuffix("Color") || key.hasSuffix("Language")
                    || key.hasSuffix("Country") || key.hasSuffix("Quality") || key.hasSuffix("repeatMode")
                    || key == "muzza.themeMode" {
                    defaults.set(stringValue, forKey: key)
                } else if key.hasSuffix("MB") || key == "muzza.playbackRate" {
                    if let doubleValue = Double(stringValue) {
                        defaults.set(key.hasSuffix("MB") ? Int(doubleValue) : doubleValue, forKey: key)
                    }
                } else if ["true", "false"].contains(stringValue.lowercased()) {
                    defaults.set(stringValue.lowercased() == "true", forKey: key)
                } else if let intValue = Int(stringValue) {
                    defaults.set(intValue, forKey: key)
                } else {
                    defaults.set(stringValue, forKey: key)
                }
            }
            if let savedRate = defaults.object(forKey: "muzza.playbackRate") as? Double,
               savedRate >= 0.5, savedRate <= 2.0 {
                playbackRate = savedRate
                player.rate = Float(savedRate)
            }
            if let savedMode = defaults.string(forKey: "muzza.repeatMode"),
               let mode = MuzzaRepeatMode(rawValue: savedMode) {
                repeatMode = mode
            }
            isShuffling = defaults.bool(forKey: "muzza.shuffle")
            if let queueData = snapshot.queue {
                let savedQueueData = try JSONEncoder().encode(queueData)
                defaults.set(savedQueueData, forKey: "muzza.queue")
            } else {
                defaults.removeObject(forKey: "muzza.queue")
            }
            liked = snapshot.liked
            playlists = snapshot.playlists
            albums = snapshot.albums
            artists = snapshot.artists
            downloads = snapshot.downloads
            recent = snapshot.recent
            recentPlayedAt = snapshot.recentPlayedAt.reduce(into: [:]) { result, entry in
                result[entry.key] = Date(timeIntervalSince1970: entry.value)
            }
            if let data = try? JSONEncoder().encode(snapshot.recentPlayedAt) {
                defaults.set(data, forKey: "muzza.recentPlayedAt")
            }
            libraryLoaded = true
            libraryChangeToken += 1
            restoreQueue()
            if hasSignedInAccount {
                for item in snapshot.liked.filter({ $0.kind == "song" }) {
                    _ = try? await MuzzaAPI.setLiked(item, liked: true)
                }
                for item in snapshot.albums + snapshot.artists + snapshot.playlists {
                    _ = try? await MuzzaAPI.setSaved(item, saved: true)
                }
            }
            await refreshLibrary()
            message = "Library backup restored."
            return true
        } catch {
            message = "Could not restore the backup: \(error.localizedDescription)"
            return false
        }
    }

    func importPlaylistExport(_ data: Data) async -> Bool {
        guard let text = String(data: data, encoding: .utf8) else {
            message = "The playlist export could not be read."
            return false
        }
        var queries: [String] = []

        if let jsonObject = try? JSONSerialization.jsonObject(with: data) {
            queries = parsePlaylistExportJSON(jsonObject).map { $0 }
        } else {
            let lines = text.components(separatedBy: .newlines).filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if let header = lines.first {
                let columns = parseCSV(header)
                let trackIndex = columns.firstIndex { ["track_name", "name", "track"].contains($0.lowercased()) }
                let artistIndex = columns.firstIndex { ["artist_name", "artists", "artist"].contains($0.lowercased()) }
                for line in lines.dropFirst() {
                    let values = parseCSV(line)
                    let name = trackIndex.flatMap { values.indices.contains($0) ? values[$0] : nil } ?? ""
                    let artist = artistIndex.flatMap { values.indices.contains($0) ? values[$0] : nil } ?? ""
                    let query = [name, artist].filter { !$0.isEmpty }.joined(separator: " ")
                    if !query.isEmpty { queries.append(query) }
                }
            }
        }
        guard !queries.isEmpty else {
            message = "No Spotify/playlist tracks were found in the export."
            return false
        }
        var songs: [MuzzaLiveItem] = []
        for query in queries {
            do {
                let response = try await MuzzaAPI.search(
                    query: query, category: "songs", hideExplicit: false, continuation: nil
                )
                if let song = response.items.first(where: { $0.kind == "song" }) {
                    songs.append(song)
                }
            } catch {
                continue
            }
        }
        guard let first = songs.first else {
            message = "The playlist export could not be matched to songs."
            return false
        }
        play(first, in: songs)
        message = "Imported \(songs.count) of \(queries.count) exported playlist tracks."
        return true
    }

    private func parsePlaylistExportJSON(_ value: Any) -> [String] {
        if let items = value as? [[String: Any]] {
            return items.compactMap { item -> String? in
                let track = (item["track"] as? [String: Any]) ?? item
                let name = (track["track_name"] as? String)
                    ?? (track["name"] as? String)
                    ?? (track["track"] as? String)
                guard let name, !name.isEmpty else { return nil }
                var artists = ""
                if let artistItems = track["artists"] as? [[String: Any]] {
                    artists = artistItems.compactMap { $0["name"] as? String }.joined(separator: ", ")
                } else if let artistName = track["artist_name"] as? String {
                    artists = artistName
                } else if let artist = track["artist"] as? String {
                    artists = artist
                }
                return [name, artists].filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
        if let object = value as? [String: Any] {
            for key in ["tracks", "items", "playlists"] {
                if let nested = object[key] {
                    let queries = parsePlaylistExportJSON(nested)
                    if !queries.isEmpty { return queries }
                }
            }
        }
        if let array = value as? [Any] {
            return array.flatMap { parsePlaylistExportJSON($0) }
        }
        return []
    }

    private func parseCSV(_ line: String) -> [String] {
        var fields: [String] = []
        var field = ""
        var quoted = false
        var characters = Array(line)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\"" {
                if quoted, index + 1 < characters.count, characters[index + 1] == "\"" {
                    field.append("\"")
                    index += 1
                } else {
                    quoted.toggle()
                }
            } else if character == ",", !quoted {
                fields.append(field.trimmingCharacters(in: .whitespaces))
                field.removeAll()
            } else {
                field.append(character)
            }
            index += 1
        }
        fields.append(field.trimmingCharacters(in: .whitespaces))
        return fields
    }

    func importM3U(_ data: Data) async -> Bool {
        guard let text = String(data: data, encoding: .utf8) else {
            message = "The M3U file could not be read."
            return false
        }
        var entries: [(title: String, url: String)] = []
        var currentTitle = ""
        var queries: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.lowercased().hasSuffix(".m3u") || line.lowercased().hasSuffix(".m3u8") {
                continue
            }
            if line.hasPrefix("#EXTINF:"), let comma = line.firstIndex(of: ",") {
                currentTitle = String(line[line.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
            } else if !line.hasPrefix("#") {
                let url = line
                if !currentTitle.isEmpty {
                    entries.append((currentTitle, url))
                    queries.append(currentTitle)
                    currentTitle = ""
                } else {
                    queries.append(url)
                }
            }
        }
        guard !queries.isEmpty else {
            message = "No playable entries were found in the M3U file."
            return false
        }
        var songs: [MuzzaLiveItem] = []
        for query in queries {
            do {
                let response = try await MuzzaAPI.search(query: query, category: "songs", hideExplicit: false, continuation: nil)
                if let song = response.items.first(where: { $0.kind == "song" }) {
                    songs.append(song)
                }
            } catch {
                continue
            }
        }
        guard let first = songs.first else {
            message = "M3U entries could not be matched to songs."
            return false
        }
        importedM3USongs = songs
        showImportPlaylistDialog = true
        message = "Matched \(songs.count) of \(queries.count) M3U entries. Choose a playlist."
        return true
    }

    func createPlaylist(_ name: String, syncToYouTube: Bool = false) async -> Bool {
        await changeLibrary { try await MuzzaAPI.createPlaylist(name, syncToYouTube: syncToYouTube) }
    }

    func setAutoplayEnabled(_ enabled: Bool) {
        if enabled {
            guard let current else {
                message = "Start a song before enabling autoplay."
                return
            }
            startRadio(current)
        } else {
            cancelRadio()
        }
    }

    func setVolume(_ value: Double) {
        guard value.isFinite else { return }
        volume = min(max(value, 0), 1)
        if !isCrossfading {
            player.volume = Float(volume) * currentVolumeMultiplier
            standbyPlayer.volume = 0
        }
    }

    // Android applies clamp(-loudnessDb, -8...8) dB via LoudnessEnhancer. AVPlayer volume
    // cannot exceed 1, so shift by the maximum boost (headroom) to preserve relative
    // loudness between tracks while only attenuating.
    private func loudnessMultiplier(_ loudnessDb: Double?) -> Float {
        guard UserDefaults.standard.bool(forKey: "muzza.normalizeAudio"),
              let loudnessDb, loudnessDb.isFinite else { return 1 }
        let gainDb = min(max(-loudnessDb, -8), 8)
        return Float(pow(10.0, (gainDb - 8) / 20.0))
    }

    private var currentVolumeMultiplier: Float { loudnessMultiplier(currentLoudnessDb) }

    func normalizationPreferenceChanged() {
        if !isCrossfading {
            player.volume = Float(volume) * currentVolumeMultiplier
        }
    }

    private func scheduleSilenceComputation(id: String, url: URL) {
        guard UserDefaults.standard.bool(forKey: "muzza.skipSilence"),
              silenceRangesBySong[id] == nil,
              !silenceComputationInFlight.contains(id) else { return }
        silenceComputationInFlight.insert(id)
        Task.detached(priority: .utility) { [weak self] in
            let ranges = muzzaComputeSilenceRanges(url: url)
            await MainActor.run {
                guard let self else { return }
                self.silenceRangesBySong[id] = ranges
                self.silenceComputationInFlight.remove(id)
            }
        }
    }

    private func skipSilenceIfNeeded(position: Double) {
        guard UserDefaults.standard.bool(forKey: "muzza.skipSilence"),
              isPlaying, !isCrossfading,
              let id = current?.id,
              let range = silenceRangesBySong[id]?.first(where: {
                  position >= $0.start && position < $0.end - 0.3
              }) else { return }
        player.seek(to: CMTime(seconds: range.end, preferredTimescale: 600))
    }

    func setPlaybackRate(_ value: Double) {
        guard value.isFinite else { return }
        playbackRate = min(max(value, 0.5), 2.0)
        UserDefaults.standard.set(playbackRate, forKey: "muzza.playbackRate")
        if isPlaying {
            player.rate = Float(playbackRate)
        }
    }

    func startSleepTimer(minutes: Int) {
        guard minutes > 0 else { return }
        cancelSleepTimer()
        sleepTimerActive = true
        let deadline = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerTask = Task {
            while !Task.isCancelled {
                let remaining = max(deadline.timeIntervalSinceNow, 0)
                sleepTimerRemaining = remaining
                if remaining <= 0 {
                    cancelSleepTimer()
                    pause()
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func startSleepTimerAtEndOfSong() {
        guard duration > position else {
            pause()
            return
        }
        cancelSleepTimer()
        sleepAtTrackEnd = true
        sleepTimerActive = true
        sleepTimerRemaining = duration - position
    }

    func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepAtTrackEnd = false
        sleepTimerActive = false
        sleepTimerRemaining = 0
    }

    func renamePlaylist(_ playlist: MuzzaLiveItem, name: String) async -> Bool {
        await changeLibrary { try await MuzzaAPI.renamePlaylist(playlist, name: name) }
    }

    func add(_ item: MuzzaLiveItem, to playlist: MuzzaLiveItem, allowDuplicate: Bool) async throws {
        guard libraryLoaded, !isLibraryBusy else {
            throw MuzzaAPIError.requestFailed("The library is not ready.")
        }
        isLibraryBusy = true
        libraryRevision += 1
        let revision = libraryRevision
        let recentAtStart = recentRevision
        defer { isLibraryBusy = false }
        let response = try await MuzzaAPI.add(item, to: playlist, allowDuplicate: allowDuplicate)
        if revision == libraryRevision {
            applyLibrary(response, includeRecent: recentAtStart == recentRevision)
        }
    }

    func deletePlaylist(_ playlist: MuzzaLiveItem) async -> Bool {
        await changeLibrary { try await MuzzaAPI.deletePlaylist(playlist) }
    }

    func remove(_ item: MuzzaLiveItem, from playlist: MuzzaLiveItem) async throws -> [MuzzaLiveItem] {
        guard !isLibraryBusy else { throw MuzzaAPIError.requestFailed("The library is busy.") }
        isLibraryBusy = true
        libraryRevision += 1
        let revision = libraryRevision
        let recentAtStart = recentRevision
        defer { isLibraryBusy = false }
        let updated = try await MuzzaAPI.remove(item, from: playlist)
        let library = try await MuzzaAPI.library()
        if revision == libraryRevision {
            applyLibrary(library, includeRecent: recentAtStart == recentRevision)
        }
        return updated.items
    }

    func reorder(_ playlist: MuzzaLiveItem, items: [MuzzaLiveItem]) async throws -> [MuzzaLiveItem] {
        guard !isLibraryBusy else { throw MuzzaAPIError.requestFailed("The library is busy.") }
        isLibraryBusy = true
        libraryRevision += 1
        let revision = libraryRevision
        let recentAtStart = recentRevision
        defer { isLibraryBusy = false }
        let updated = try await MuzzaAPI.reorderPlaylist(playlist, items: items)
        let library = try await MuzzaAPI.library()
        if revision == libraryRevision {
            applyLibrary(library, includeRecent: recentAtStart == recentRevision)
        }
        return updated.items
    }

    private func changeLibrary(_ action: () async throws -> MuzzaLiveResponse) async -> Bool {
        guard libraryLoaded, !isLibraryBusy else {
            message = "The library is not ready."
            return false
        }
        isLibraryBusy = true
        libraryRevision += 1
        let revision = libraryRevision
        let recentAtStart = recentRevision
        defer { isLibraryBusy = false }
        do {
            let response = try await action()
            if revision == libraryRevision {
                applyLibrary(response, includeRecent: recentAtStart == recentRevision)
            }
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    private func withCreators(_ items: [MuzzaLiveItem]) -> [MuzzaLiveItem] {
        items.map { item in
            guard ["album", "playlist"].contains(item.kind), item.hasGenericSubtitle else { return item }
            if let names = item.artists?.map(\.name).filter({ !$0.isEmpty }), !names.isEmpty {
                return item.withSubtitle(names.joined(separator: ", "))
            }
            return item
        }
    }

    private func shouldSyncRemoteLibrary(key: String, force: Bool) -> Bool {
        guard !force,
              let lastSync = UserDefaults.standard.object(forKey: key) as? Date else { return true }
        return Date().timeIntervalSince(lastSync) >= 5 * 60
    }

    private func resetRemoteSyncTimestamps() {
        UserDefaults.standard.removeObject(forKey: "muzza.lastRemoteLikesSync")
        UserDefaults.standard.removeObject(forKey: "muzza.lastRemoteCollectionsSync")
    }

    private func applyLibrary(_ response: MuzzaLiveResponse, includeRecent: Bool) {
        var changed = false
        let nextPlaylists = withCreators(response.playlists).map { $0.withEditable(true) }
        let nextAlbums = withCreators(response.albums)
        if liked != response.items {
            liked = response.items
            changed = true
        }
        if playlists != nextPlaylists {
            playlists = nextPlaylists
            changed = true
        }
        if albums != nextAlbums {
            albums = nextAlbums
            changed = true
        }
        if artists != response.artists {
            artists = response.artists
            changed = true
        }
        if downloads != response.downloads {
            downloads = response.downloads
            changed = true
        }
        if includeRecent, recent != response.recent {
            recent = response.recent
            changed = true
        }
        libraryError = nil
        if changed { libraryChangeToken += 1 }
    }

    private func mergeRecent(_ incoming: [MuzzaLiveItem]) {
        guard !incoming.isEmpty else { return }
        var itemsByID = recent.reduce(into: [String: MuzzaLiveItem]()) { result, item in
            result[item.id] = item
        }
        for item in incoming {
            if let current = itemsByID[item.id],
               (current.playedAt ?? "") >= (item.playedAt ?? "") {
                continue
            }
            itemsByID[item.id] = item
        }
        let updated = Array(
            itemsByID.values
                .sorted { ($0.playedAt ?? "") > ($1.playedAt ?? "") }
                .prefix(100)
        )
        if recent != updated { recent = updated }
    }

    func play(
        _ item: MuzzaLiveItem,
        in items: [MuzzaLiveItem]? = nil,
        startingAt requestedIndex: Int? = nil,
        queueTitle: String? = nil
    ) {
        guard item.kind == "song" else {
            message = "This item is not a playable song."
            return
        }
        cancelRadio()
        queueIdentity = UUID()
        queueRevision += 1
        let songs = (items ?? [item]).filter { $0.kind == "song" }
        let selectedIndex = requestedIndex.flatMap { index in
            songs.indices.contains(index) && songs[index].id == item.id ? index : nil
        } ?? songs.firstIndex(where: { $0.id == item.id })
        if let index = selectedIndex {
            queue = songs
            queueIndex = index
        } else {
            queue = [item]
            queueIndex = 0
        }
        self.queueTitle = queueTitle ?? item.title
        queueTokens = queue.map { _ in UUID() }
        originalQueue = queue
        originalTokens = queueTokens
        if isShuffling && !shuffleUpcoming() {
            isShuffling = false
            UserDefaults.standard.set(false, forKey: "muzza.shuffle")
        }
        persistQueue()
        start(item)
    }

    func playShuffled(_ items: [MuzzaLiveItem], queueTitle: String? = nil) {
        let songs = items.filter { $0.kind == "song" }
        guard let first = songs.shuffled().first else {
            message = "This item is not a playable song."
            return
        }
        cancelRadio()
        queueIdentity = UUID()
        queueRevision += 1

        var shuffled = songs
        shuffled.shuffle()
        let originalTokens = songs.map { _ in UUID() }
        let shuffledTokens = shuffled.map { item in
            if let index = songs.firstIndex(where: { $0.id == item.id }) {
                return originalTokens[index]
            }
            return UUID()
        }

        queue = shuffled
        self.queueTitle = queueTitle ?? first.title
        queueTokens = shuffledTokens
        queueIndex = max(0, shuffled.firstIndex(where: { $0.id == first.id }) ?? 0)
        originalQueue = songs
        self.originalTokens = originalTokens
        isShuffling = true
        UserDefaults.standard.set(true, forKey: "muzza.shuffle")
        persistQueue()
        start(queue[queueIndex])
    }

    func playQueued(at index: Int) {
        guard queue.indices.contains(index) else {
            message = "The selected queue item is unavailable."
            return
        }
        pendingRadioAdvance = nil
        queueIndex = index
        queueRevision += 1
        persistQueue()
        start(queue[index])
    }

    func startRadio(
        _ item: MuzzaLiveItem,
        endpoint radioEndpoint: MuzzaRadioEndpoint? = nil,
        queueTitle: String? = nil
    ) {
        guard item.kind == "song" else {
            message = "This item is not a playable song."
            return
        }
        if current?.id == item.id, queueTokens.indices.contains(queueIndex),
           player.currentItem != nil || isLoadingAudio {
            let token = queueTokens[queueIndex]
            let selected = current ?? item
            cancelRadio()
            queueIdentity = UUID()
            queueRevision += 1
            queue = [selected]
            queueTokens = [token]
            originalQueue = queue
            originalTokens = queueTokens
            queueIndex = 0
            persistQueue()
        } else {
            play(item, queueTitle: queueTitle)
        }
        if let queueTitle { self.queueTitle = queueTitle }

        guard let selected = current, queueTokens.indices.contains(queueIndex) else { return }
        let currentToken = queueTokens[queueIndex]
        let identity = queueIdentity
        let revision = queueRevision
        let endpoint = radioEndpoint ?? MuzzaRadioEndpoint(
            videoId: item.id,
            playlistId: nil,
            playlistSetVideoId: nil,
            params: nil,
            index: nil
        )
        let requestID = UUID()
        radioRequestID = requestID
        isLoadingRadio = true
        radioTask = Task {
            defer {
                if queueIdentity == identity && radioRequestID == requestID {
                    isLoadingRadio = false
                    radioTask = nil
                }
            }

            do {
                let response = try await MuzzaAPI.radio(
                    endpoint: endpoint, continuation: nil,
                    hideExplicit: UserDefaults.standard.bool(forKey: "muzza.hideExplicit")
                )
                guard !Task.isCancelled, queueIdentity == identity else { return }
                guard queueRevision == revision else {
                    pendingRadioAdvance = nil
                    message = "Radio was not applied because the queue changed."
                    return
                }
                guard let nextEndpoint = response.radioEndpoint,
                      response.items.contains(where: { $0.id != selected.id }) else {
                    throw MuzzaAPIError.requestFailed("YouTube did not return radio tracks.")
                }
                let radioItems = response.items.filter { $0.kind == "song" }
                guard let aligned = MuzzaMediaRules.alignRadioQueue(
                    items: radioItems,
                    currentID: selected.id,
                    preferredIndex: response.currentIndex,
                    id: { $0.id }
                ) else {
                    throw MuzzaAPIError.requestFailed("YouTube did not return radio tracks.")
                }
                var items = aligned.items
                var index = aligned.index
                if !items.contains(where: { $0.id == selected.id }) {
                    items.insert(selected, at: 0)
                    index = 0
                } else if let selectedIndex = items.firstIndex(where: { $0.id == selected.id }) {
                    index = selectedIndex
                }
                var tokens = items.map { _ in UUID() }
                tokens[index] = currentToken
                queue = items
                queueTokens = tokens
                queueIndex = index
                originalQueue = items
                originalTokens = tokens
                if isShuffling && !shuffleUpcoming() {
                    isShuffling = false
                    UserDefaults.standard.set(false, forKey: "muzza.shuffle")
                }
                self.radioEndpoint = nextEndpoint
                radioContinuation = response.continuation
                hasRadioContinuation = response.continuation != nil
                queueRevision += 1
                persistQueue()
                if pendingRadioAdvance == currentToken {
                    pendingRadioAdvance = nil
                    isLoadingRadio = false
                    next()
                }
            } catch {
                guard !Task.isCancelled, queueIdentity == identity else { return }
                pendingRadioAdvance = nil
                message = "Could not start radio: \(error.localizedDescription)"
            }
        }
    }

    func playCollection(_ item: MuzzaLiveItem, shuffled: Bool = false, radio: Bool = false) {
        guard !isLoadingCollection else { return }
        isLoadingCollection = true
        let queueIdentityAtRequest = queueIdentity
        let queueRevisionAtRequest = queueRevision
        Task {
            defer { isLoadingCollection = false }
            do {
                let response = try await MuzzaAPI.collection(
                    MuzzaCollectionRoute(item: item),
                    hideExplicit: UserDefaults.standard.bool(forKey: "muzza.hideExplicit")
                )
                guard queueIdentity == queueIdentityAtRequest,
                      queueRevision == queueRevisionAtRequest else { return }
                var seen = Set<String>()
                let songs = (response.items + response.sections.flatMap(\.items)).filter {
                    $0.kind == "song" && seen.insert($0.id).inserted
                }
                guard let first = songs.first else {
                    throw MuzzaAPIError.requestFailed("This collection has no playable songs.")
                }
                if radio {
                    guard let endpoint = response.collection?.radioEndpoint ?? item.radioEndpoint else {
                        throw MuzzaAPIError.requestFailed("YouTube did not provide a radio endpoint for this collection.")
                    }
                    startCollectionRadio(
                        endpoint: endpoint,
                        excludingTrackID: first.id,
                        queueTitle: item.title
                    )
                } else if shuffled {
                    playShuffled(songs, queueTitle: item.title)
                } else {
                    play(first, in: songs, startingAt: 0, queueTitle: item.title)
                }
            } catch {
                guard queueIdentity == queueIdentityAtRequest,
                      queueRevision == queueRevisionAtRequest else { return }
                message = error.localizedDescription
            }
        }
    }

    private func startCollectionRadio(
        endpoint: MuzzaRadioEndpoint,
        excludingTrackID: String,
        queueTitle: String?
    ) {
        cancelRadio()
        queueIdentity = UUID()
        let identity = queueIdentity
        let requestID = UUID()
        radioRequestID = requestID
        isLoadingRadio = true
        radioTask = Task {
            defer {
                if queueIdentity == identity && radioRequestID == requestID {
                    isLoadingRadio = false
                    radioTask = nil
                }
            }

            do {
                let response = try await MuzzaAPI.radio(
                    endpoint: endpoint,
                    continuation: nil,
                    hideExplicit: UserDefaults.standard.bool(forKey: "muzza.hideExplicit")
                )
                guard !Task.isCancelled, queueIdentity == identity else { return }
                let radioItems = response.items.filter { $0.kind == "song" }
                guard let aligned = MuzzaMediaRules.alignRadioQueue(
                    items: radioItems,
                    currentID: nil,
                    excludedIDs: [excludingTrackID],
                    preferredIndex: response.currentIndex,
                    id: { $0.id }
                ) else {
                    throw MuzzaAPIError.requestFailed("YouTube did not return radio tracks.")
                }
                guard let nextEndpoint = response.radioEndpoint else {
                    throw MuzzaAPIError.requestFailed("YouTube did not return a radio continuation.")
                }

                var items = aligned.items
                guard let selected = items.indices.contains(aligned.index) ? items[aligned.index] : nil else {
                    throw MuzzaAPIError.requestFailed("The radio queue is invalid.")
                }
                let tokens = items.map { _ in UUID() }
                queue = items
                queueTokens = tokens
                queueIndex = aligned.index
                originalQueue = items
                originalTokens = tokens
                if isShuffling && !shuffleUpcoming() {
                    isShuffling = false
                    UserDefaults.standard.set(false, forKey: "muzza.shuffle")
                }
                self.radioEndpoint = nextEndpoint
                radioContinuation = response.continuation
                hasRadioContinuation = response.continuation != nil
                if let queueTitle { self.queueTitle = queueTitle }
                queueRevision += 1
                persistQueue()
                start(selected)
            } catch {
                guard !Task.isCancelled, queueIdentity == identity else { return }
                pendingRadioAdvance = nil
                message = "Could not start radio: \(error.localizedDescription)"
            }
        }
    }

    func loadMoreRadioIfNeeded(appearingAt index: Int) {
        guard radioContinuation != nil,
              !isLoadingRadio,
              index >= max(queue.count - 5, 0) else { return }
        loadMoreRadio(advance: false)
    }

    private func loadMoreRadio(advance: Bool) {
        guard let endpoint = radioEndpoint, let token = radioContinuation,
              queueTokens.indices.contains(queueIndex) else { return }
        if advance { pendingRadioAdvance = queueTokens[queueIndex] }
        guard !isLoadingRadio else { return }
        let identity = queueIdentity
        let requestID = UUID()
        radioRequestID = requestID
        isLoadingRadio = true
        radioTask = Task {
            defer {
                if queueIdentity == identity && radioRequestID == requestID {
                    isLoadingRadio = false
                    radioTask = nil
                }
            }
            do {
                let response = try await MuzzaAPI.radio(
                    endpoint: endpoint, continuation: token,
                    hideExplicit: UserDefaults.standard.bool(forKey: "muzza.hideExplicit")
                )
                guard !Task.isCancelled, queueIdentity == identity else { return }
                guard let nextEndpoint = response.radioEndpoint, response.continuation != token else {
                    throw MuzzaAPIError.requestFailed("YouTube returned an invalid radio continuation.")
                }
                var items = response.items
                if items.first?.id == queue.last?.id { items.removeFirst() }
                radioEndpoint = nextEndpoint
                radioContinuation = response.continuation
                hasRadioContinuation = response.continuation != nil
                if !items.isEmpty {
                    let tokens = items.map { _ in UUID() }
                    originalQueue.append(contentsOf: items)
                    originalTokens.append(contentsOf: tokens)
                    var additions = Array(zip(items, tokens))
                    if isShuffling { additions.shuffle() }
                    queue.append(contentsOf: additions.map(\.0))
                    queueTokens.append(contentsOf: additions.map(\.1))
                    queueRevision += 1
                }
                persistQueue()
                let currentToken = queueTokens.indices.contains(queueIndex) ? queueTokens[queueIndex] : nil
                let shouldAdvance = pendingRadioAdvance != nil && pendingRadioAdvance == currentToken
                pendingRadioAdvance = nil
                isLoadingRadio = false
                if shouldAdvance {
                    if items.isEmpty {
                        player.pause()
                        if response.continuation != nil {
                            message = "No additional radio tracks were returned. Try again."
                        }
                    } else {
                        next()
                    }
                }
            } catch {
                guard !Task.isCancelled, queueIdentity == identity else { return }
                pendingRadioAdvance = nil
                message = "Could not load more radio tracks: \(error.localizedDescription)"
            }
        }
    }

    private func cancelRadio() {
        radioTask?.cancel()
        radioRequestID = UUID()
        radioTask = nil
        isLoadingRadio = false
        radioEndpoint = nil
        radioContinuation = nil
        hasRadioContinuation = false
        pendingRadioAdvance = nil
    }

    func enqueue(_ item: MuzzaLiveItem, playNext: Bool) {
        guard item.kind == "song" else {
            message = "This item is not a playable song."
            return
        }
        let token = UUID()
        if queue.isEmpty {
            queue = [item]
            queueTokens = [token]
            originalQueue = queue
            originalTokens = queueTokens
            queueIndex = 0
            current = item
            queueRevision += 1
            persistQueue()
            updateNowPlaying()
            return
        }
        guard queueTokens.indices.contains(queueIndex), queue.count == queueTokens.count,
              originalQueue.count == originalTokens.count,
              let originalIndex = originalTokens.firstIndex(of: queueTokens[queueIndex]) else {
            message = "The queue could not be updated."
            return
        }
        let insertion = playNext ? queueIndex + 1 : queue.count
        queue.insert(item, at: insertion)
        queueTokens.insert(token, at: insertion)
        if isShuffling {
            let originalInsertion = playNext ? originalIndex + 1 : originalQueue.count
            originalQueue.insert(item, at: originalInsertion)
            originalTokens.insert(token, at: originalInsertion)
        } else {
            originalQueue = queue
            originalTokens = queueTokens
        }
        queueRevision += 1
        persistQueue()
    }

    // Used by Listen Together guests to mirror the host's upcoming tracks without restarting playback.
    func replaceUpcoming(with items: [MuzzaLiveItem]) {
        guard queue.indices.contains(queueIndex), queue.count == queueTokens.count else { return }
        let songs = items.filter { $0.kind == "song" }
        guard songs.map(\.id) != queue.dropFirst(queueIndex + 1).map(\.id) else { return }
        queue = Array(queue.prefix(queueIndex + 1)) + songs
        queueTokens = Array(queueTokens.prefix(queueIndex + 1)) + songs.map { _ in UUID() }
        originalQueue = queue
        originalTokens = queueTokens
        queueRevision += 1
        persistQueue()
    }

    func replaceQueueWithoutCurrent(with items: [MuzzaLiveItem], title: String?) {
        let songs = items.filter { $0.kind == "song" }
        if current == nil, queueTitle == title, queue.map(\.id) == songs.map(\.id) { return }
        cancelRadio()
        stopCurrentItem()
        queue = songs
        queueTokens = queue.map { _ in UUID() }
        originalQueue = queue
        originalTokens = queueTokens
        queueIndex = 0
        queueTitle = title
        current = nil
        updateNowPlaying()
        persistQueue()
    }

    func moveQueue(from offsets: IndexSet, to destination: Int) {
        guard !offsets.isEmpty, offsets.allSatisfy({ queue.indices.contains($0) }),
              destination >= 0, destination <= queue.count, queue.count == queueTokens.count,
              queueTokens.indices.contains(queueIndex) else {
            message = "The queue could not be reordered."
            return
        }
        let currentToken = queueTokens[queueIndex]
        var reordered = queue
        var reorderedTokens = queueTokens
        reordered.move(fromOffsets: offsets, toOffset: destination)
        reorderedTokens.move(fromOffsets: offsets, toOffset: destination)
        guard let index = reorderedTokens.firstIndex(of: currentToken) else {
            message = "The current song is missing from the queue."
            return
        }
        queue = reordered
        queueTokens = reorderedTokens
        queueIndex = index
        if !isShuffling {
            originalQueue = queue
            originalTokens = queueTokens
        }
        queueRevision += 1
        persistQueue()
    }

    func removeFromQueue(at offsets: IndexSet) {
        guard !offsets.isEmpty, offsets.allSatisfy({ queue.indices.contains($0) }),
              queueTokens.count == queue.count, queueTokens.indices.contains(queueIndex),
              originalQueue.count == originalTokens.count else {
            message = "The queue could not be updated."
            return
        }
        let wasPlaying = isPlaying || isLoadingAudio
        let removedCurrent = offsets.contains(queueIndex)
        let newIndex = MuzzaQueueRules.indexAfterRemoving(current: queueIndex, count: queue.count, indices: offsets)
        let removedTokens = Set(offsets.map { queueTokens[$0] })
        var remaining = queue
        var remainingTokens = queueTokens
        remaining.remove(atOffsets: offsets)
        remainingTokens.remove(atOffsets: offsets)
        let originals = zip(originalTokens, originalQueue).filter { !removedTokens.contains($0.0) }
        guard remaining.count == originals.count, remaining.isEmpty || newIndex != nil else {
            message = "The queue could not be updated."
            return
        }
        queue = remaining
        queueTokens = remainingTokens
        originalTokens = originals.map(\.0)
        originalQueue = originals.map(\.1)
        if let newIndex {
            queueIndex = newIndex
            if removedCurrent {
                if wasPlaying {
                    start(queue[newIndex])
                } else {
                    stopCurrentItem()
                    current = queue[newIndex]
                    updateNowPlaying()
                }
            }
        } else {
            cancelRadio()
            queueIdentity = UUID()
            stopCurrentItem()
            queueIndex = 0
            current = nil
            updateNowPlaying()
        }
        queueRevision += 1
        persistQueue()
    }

    func removePlayedFromQueue() {
        guard queueIndex > 0 else { return }
        removeFromQueue(at: IndexSet(integersIn: 0..<queueIndex))
    }

    func removeUpcomingFromQueue() {
        guard queue.indices.contains(queueIndex), queueIndex + 1 < queue.count else { return }
        removeFromQueue(at: IndexSet(integersIn: (queueIndex + 1)..<queue.count))
    }

    func clearQueue() {
        cancelRadio()
        queueIdentity = UUID()
        queueRevision += 1
        queue = []
        queueTokens = []
        originalQueue = []
        originalTokens = []
        queueIndex = 0
        stopCurrentItem()
        current = nil
        updateNowPlaying()
        persistQueue()
    }

    func toggle() {
        if isPlaying || isLoadingAudio {
            pause()
        } else {
            resume()
        }
    }

    func pause() {
        pendingRadioAdvance = nil
        if isCrossfading { cancelCrossfade(resetIncoming: true) }
        if isLoadingAudio {
            stopCurrentItem()
        } else {
            player.pause()
        }
    }

    func resume() {
        guard let current else { return }
        if player.currentItem == nil {
            start(current)
        } else {
            if duration > 0, position >= duration - 0.5 { seek(to: 0) }
            player.playImmediately(atRate: Float(playbackRate))
        }
    }

    func next(finishedNaturally: Bool = false) {
        if queueTokens.indices.contains(queueIndex), queueIndex == queue.count - 1,
           !(finishedNaturally && repeatMode == .one) {
            if isLoadingRadio {
                pendingRadioAdvance = queueTokens[queueIndex]
                return
            }
            if radioContinuation != nil {
                loadMoreRadio(advance: true)
                return
            }
        }
        guard let index = MuzzaQueueRules.nextIndex(
            current: queueIndex, count: queue.count, repeatMode: repeatMode, automatic: finishedNaturally
        ) else {
            player.pause()
            return
        }
        queueIndex = index
        queueRevision += 1
        persistQueue()
        start(queue[queueIndex])
    }

    func previous() {
        pendingRadioAdvance = nil
        if position > 3 {
            seek(to: 0)
            return
        }
        guard let index = MuzzaQueueRules.previousIndex(
            current: queueIndex, count: queue.count, repeatMode: repeatMode
        ) else {
            seek(to: 0)
            return
        }
        queueIndex = index
        queueRevision += 1
        persistQueue()
        start(queue[index])
    }

    func toggleShuffle() {
        if queue.isEmpty {
            isShuffling.toggle()
        } else if isShuffling {
            guard queueTokens.indices.contains(queueIndex),
                  originalQueue.count == originalTokens.count,
                  let index = originalTokens.firstIndex(of: queueTokens[queueIndex]) else {
                message = "The queue order could not be restored."
                return
            }
            queue = originalQueue
            queueTokens = originalTokens
            queueIndex = index
            isShuffling = false
        } else {
            originalQueue = queue
            originalTokens = queueTokens
            guard shuffleUpcoming() else { return }
            isShuffling = true
        }
        UserDefaults.standard.set(isShuffling, forKey: "muzza.shuffle")
        queueRevision += 1
        persistQueue()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "muzza.repeatMode")
    }

    private func shuffleUpcoming() -> Bool {
        guard queue.count == queueTokens.count,
              let shuffled = MuzzaQueueRules.shuffleUpcoming(Array(zip(queue, queueTokens)), currentIndex: queueIndex) else {
            message = "The queue could not be shuffled."
            return false
        }
        queue = shuffled.map(\.0)
        queueTokens = shuffled.map(\.1)
        return true
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        pendingRadioAdvance = nil
        let target = duration > 0 ? min(seconds, duration) : seconds
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    func queuePreferenceChanged(_ enabled: Bool) {
        if enabled {
            persistQueue()
        } else {
            UserDefaults.standard.removeObject(forKey: "muzza.queue")
        }
    }

    func download(_ item: MuzzaLiveItem) {
        guard item.kind == "song", libraryLoaded, !downloading.contains(item.id), !isDownloaded(item) else {
            message = "This song cannot be downloaded right now."
            return
        }
        downloading.insert(item.id)
        downloadTasks[item.id] = Task {
            var filename: String?
            defer {
                downloading.remove(item.id)
                downloadTasks.removeValue(forKey: item.id)
            }
            do {
                let stream = try await MuzzaAPI.audio(for: item)
                guard let rawURL = stream.audioUrl, let url = URL(string: rawURL) else {
                    throw MuzzaAPIError.invalidAudioURL
                }
                let saved = try await MuzzaDownloadStore.download(
                    url: url, headers: stream.headers, expectedLength: stream.contentLength
                )
                filename = saved
                try Task.checkCancellation()
                guard !isLibraryBusy else { throw MuzzaAPIError.requestFailed("The library is busy. Try again.") }
                libraryRevision += 1
                let revision = libraryRevision
                let recentAtStart = recentRevision
                let response: MuzzaLiveResponse
                do {
                    isLibraryBusy = true
                    defer { isLibraryBusy = false }
                    response = try await MuzzaAPI.markDownloaded(item, filename: saved)
                }
                if revision == libraryRevision {
                    applyLibrary(response, includeRecent: recentAtStart == recentRevision)
                }
                filename = nil
            } catch {
                if let filename {
                    do {
                        try MuzzaDownloadStore.removeFileIfPresent(filename)
                    } catch let cleanupError {
                        message = "Could not remove an unfinished download: \(cleanupError.localizedDescription)"
                        return
                    }
                }
                if !Task.isCancelled && !(error is CancellationError) { message = error.localizedDescription }
            }
        }
    }

    func removeDownload(_ item: MuzzaLiveItem) async -> Bool {
        guard libraryLoaded, !isLibraryBusy,
              let saved = downloads.first(where: { $0.id == item.id }),
              let filename = saved.downloadPath else {
            message = "The downloaded song is unavailable."
            return false
        }
        isLibraryBusy = true
        libraryRevision += 1
        let revision = libraryRevision
        let recentAtStart = recentRevision
        defer { isLibraryBusy = false }
        do {
            try MuzzaDownloadStore.removeFileIfPresent(filename)
            let response = try await MuzzaAPI.clearDownload(id: item.id)
            if revision == libraryRevision {
                applyLibrary(response, includeRecent: recentAtStart == recentRevision)
            }
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func clearDownloads() async -> Bool {
        let items = downloads
        guard !items.isEmpty else { return true }
        var succeeded = true
        for item in items {
            if await removeDownload(item) == false {
                succeeded = false
            }
        }
        return succeeded
    }

    func stopForSignOut() {
        for task in downloadTasks.values { task.cancel() }
        cancelRadio()
        stopCurrentItem()
        hasSignedInAccount = false
        resetRemoteSyncTimestamps()
        likeOverrides.removeAll()
        persistQueue()
        updateNowPlaying()
    }

    private func stopCurrentItem() {
        playbackTask?.cancel()
        prefetchTask?.cancel()
        crossfadeTask?.cancel()
        prefetchTask = nil
        crossfadeTask = nil
        isCrossfading = false
        clearPrefetchedTrack()
        playbackID = UUID()
        finishedPlaybackID = nil
        currentLoudnessDb = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        standbyPlayer.pause()
        standbyPlayer.replaceCurrentItem(with: nil)
        player.volume = Float(volume)
        standbyPlayer.volume = 0
        resourceLoader?.invalidate()
        resourceLoader = nil
        clearItemObservers()
        isLoadingAudio = false
        isPlaying = false
        progress.update(position: 0, duration: 0)
    }

    func accountDidChange(isSignedIn: Bool) {
        if hasSignedInAccount != isSignedIn { resetRemoteSyncTimestamps() }
        hasSignedInAccount = isSignedIn
        likeOverrides.removeAll()
    }

    private func start(_ item: MuzzaLiveItem) {
        stopCurrentItem()
        let id = playbackID
        finishedPlaybackID = nil
        current = item
        progress.update(position: 0, duration: Double(item.duration ?? 0))
        isLoadingAudio = true
        updateNowPlaying()

        playbackTask = Task {
            do {
                let prepared = try await prepareAudioAsset(for: item, purpose: .playing)
                guard !Task.isCancelled, id == playbackID else { return }
                resourceLoader = prepared.loader
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                try AVAudioSession.sharedInstance().setActive(true)
                let playerItem = AVPlayerItem(asset: prepared.asset)
                if let duration = item.duration, duration > 0 {
                    playerItem.forwardPlaybackEndTime = CMTime(seconds: Double(duration), preferredTimescale: 600)
                }
                observe(playerItem, playbackID: id)
                currentLoudnessDb = prepared.loudnessDb
                player.volume = Float(volume) * currentVolumeMultiplier
                standbyPlayer.volume = 0
                player.replaceCurrentItem(with: playerItem)
                player.playImmediately(atRate: Float(playbackRate))
                prefetchNextTrack()
            } catch {
                guard !Task.isCancelled, id == playbackID else { return }
                isLoadingAudio = false
                resourceLoader?.invalidate()
                resourceLoader = nil
                if UserDefaults.standard.bool(forKey: "muzza.autoSkipError") {
                    message = nil
                    next()
                } else {
                    message = error.localizedDescription
                }
            }
        }
    }

    private func prepareAudioAsset(
        for item: MuzzaLiveItem,
        purpose: MuzzaAudioPreparationPurpose
    ) async throws -> PreparedAudioAsset {
        if MuzzaLocalLibrary.isLocal(item) {
            guard let local = MuzzaLocalLibrary.fileURL(for: item.id) else { throw MuzzaDownloadError.missingFile }
            scheduleSilenceComputation(id: item.id, url: local)
            return PreparedAudioAsset(asset: AVURLAsset(url: local), loader: nil)
        }
        if let cached = MuzzaAudioCache.cachedURL(for: item.id) {
            scheduleSilenceComputation(id: item.id, url: cached)
            return PreparedAudioAsset(asset: AVURLAsset(url: cached), loader: nil)
        }
        let download = try await MuzzaAPI.downloadInfo(id: item.id)
        if let stored = download.items.first {
            guard let filename = stored.downloadPath else { throw MuzzaDownloadError.missingFile }
            let fileURL = try MuzzaDownloadStore.existingFileURL(for: filename)
            scheduleSilenceComputation(id: item.id, url: fileURL)
            return PreparedAudioAsset(asset: AVURLAsset(url: fileURL), loader: nil)
        }
        let response = try await MuzzaAPI.audio(for: item)
        guard let rawURL = response.audioUrl, let url = URL(string: rawURL),
              url.scheme?.lowercased() == "https" else {
            throw MuzzaAPIError.invalidAudioURL
        }
        if MuzzaMediaRules.shouldCachePreparedAudio(purpose: purpose) {
            MuzzaAudioCache.store(item, url: url, headers: response.headers, expectedLength: response.contentLength)
        }
        let loudnessDb = response.loudnessDb ?? response.perceptualLoudnessDb
        let userAgent = response.headers.first { $0.key.lowercased() == "user-agent" }?.value
        let needsHeaders = response.headers.keys.contains { $0.lowercased() != "user-agent" }
        if needsHeaders {
            let loader = MuzzaResourceLoader(url: url, headers: response.headers)
            return PreparedAudioAsset(asset: try loader.makeAsset(), loader: loader, loudnessDb: loudnessDb)
        }
        if let userAgent {
            return PreparedAudioAsset(
                asset: AVURLAsset(url: url, options: [AVURLAssetHTTPUserAgentKey: userAgent]),
                loader: nil,
                loudnessDb: loudnessDb
            )
        }
        return PreparedAudioAsset(asset: AVURLAsset(url: url), loader: nil, loudnessDb: loudnessDb)
    }

    private var configuredCrossfadeDuration: Double {
        MuzzaMediaRules.crossfadeDuration(
            seconds: UserDefaults.standard.integer(forKey: "muzza.crossfadeSeconds")
        )
    }

    func crossfadeSettingChanged() {
        if configuredCrossfadeDuration == 0 {
            cancelCrossfade(resetIncoming: true)
            prefetchTask?.cancel()
            prefetchTask = nil
            clearPrefetchedTrack()
        } else {
            prefetchNextTrack()
        }
    }

    private func nextTrackIndexForCrossfade() -> Int? {
        guard repeatMode != .one else { return nil }
        return MuzzaQueueRules.nextIndex(
            current: queueIndex, count: queue.count, repeatMode: repeatMode, automatic: true
        )
    }

    private func clearPrefetchedTrack() {
        prefetchedResourceLoader?.invalidate()
        prefetchedResourceLoader = nil
        prefetchedTrackID = nil
        prefetchedLoudnessDb = nil
        prefetchedQueueRevision = -1
        standbyPlayer.pause()
        standbyPlayer.replaceCurrentItem(with: nil)
        standbyPlayer.volume = 0
    }

    private func prefetchNextTrack() {
        guard configuredCrossfadeDuration > 0,
              let index = nextTrackIndexForCrossfade(),
              queue.indices.contains(index) else {
            prefetchTask?.cancel()
            prefetchTask = nil
            clearPrefetchedTrack()
            return
        }
        let next = queue[index]
        guard prefetchedTrackID != next.id || prefetchedQueueRevision != queueRevision else { return }
        prefetchTask?.cancel()
        clearPrefetchedTrack()
        let expectedPlaybackID = playbackID
        let expectedQueueRevision = queueRevision
        prefetchTask = Task { @MainActor in
            do {
                let prepared = try await prepareAudioAsset(for: next, purpose: .prefetch)
                guard !Task.isCancelled,
                      playbackID == expectedPlaybackID,
                      queueRevision == expectedQueueRevision,
                      nextTrackIndexForCrossfade() == index,
                      queue.indices.contains(index),
                      queue[index].id == next.id else {
                    prepared.loader?.invalidate()
                    return
                }
                let playable = try await prepared.asset.load(.isPlayable)
                guard playable, !Task.isCancelled,
                      playbackID == expectedPlaybackID,
                      queueRevision == expectedQueueRevision else {
                    prepared.loader?.invalidate()
                    return
                }
                let item = AVPlayerItem(asset: prepared.asset)
                if let duration = next.duration, duration > 0 {
                    item.forwardPlaybackEndTime = CMTime(seconds: Double(duration), preferredTimescale: 600)
                }
                standbyPlayer.replaceCurrentItem(with: item)
                standbyPlayer.volume = 0
                prefetchedTrackID = next.id
                prefetchedLoudnessDb = prepared.loudnessDb
                prefetchedQueueRevision = expectedQueueRevision
                prefetchedResourceLoader = prepared.loader
            } catch {
                guard !Task.isCancelled, playbackID == expectedPlaybackID else { return }
            }
        }
    }

    private func beginCrossfadeIfNeeded(position: Double, duration: Double) {
        let fadeDuration = min(configuredCrossfadeDuration, duration / 2)
        guard !isCrossfading, !sleepAtTrackEnd, !MuzzaListenTogether.shared.isActive,
              isPlaying, duration > 1, fadeDuration > 0,
              position >= duration - fadeDuration,
              let index = nextTrackIndexForCrossfade(),
              queue.indices.contains(index),
              prefetchedTrackID == queue[index].id,
              prefetchedQueueRevision == queueRevision,
              standbyPlayer.currentItem != nil else { return }

        let expectedPlaybackID = playbackID
        let expectedQueueRevision = queueRevision
        let expectedTrackID = queue[index].id
        let steps = max(1, Int(fadeDuration * 20))
        isCrossfading = true
        standbyPlayer.seek(to: .zero)
        standbyPlayer.volume = 0
        standbyPlayer.playImmediately(atRate: Float(playbackRate))
        crossfadeTask = Task { @MainActor in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, playbackID == expectedPlaybackID,
                      queueRevision == expectedQueueRevision, isCrossfading else { return }
                let gains = MuzzaMediaRules.crossfadeGains(progress: Double(step) / Double(steps))
                player.volume = Float(volume * gains.outgoing) * currentVolumeMultiplier
                standbyPlayer.volume = Float(volume * gains.incoming) * loudnessMultiplier(prefetchedLoudnessDb)
            }
            guard !Task.isCancelled else { return }
            finishCrossfade(
                to: index,
                trackID: expectedTrackID,
                playbackID: expectedPlaybackID,
                queueRevision: expectedQueueRevision
            )
        }
    }

    private func finishCrossfade(
        to index: Int,
        trackID: String,
        playbackID expectedPlaybackID: UUID,
        queueRevision expectedQueueRevision: Int
    ) {
        guard playbackID == expectedPlaybackID,
              queueRevision == expectedQueueRevision,
              queue.indices.contains(index),
              queue[index].id == trackID,
              prefetchedTrackID == trackID,
              let incomingItem = standbyPlayer.currentItem else {
            cancelCrossfade(resetIncoming: true)
            return
        }
        let outgoingPlayer = player
        let incomingLoader = prefetchedResourceLoader
        clearItemObservers()
        usesSecondaryPlayer.toggle()
        outgoingPlayer.pause()
        outgoingPlayer.replaceCurrentItem(with: nil)
        outgoingPlayer.volume = Float(volume)
        resourceLoader?.invalidate()
        resourceLoader = incomingLoader
        prefetchedResourceLoader = nil
        prefetchedTrackID = nil
        currentLoudnessDb = prefetchedLoudnessDb
        prefetchedLoudnessDb = nil
        prefetchedQueueRevision = -1
        isCrossfading = false
        crossfadeTask = nil
        queueIndex = index
        queueRevision += 1
        current = queue[index]
        playbackID = UUID()
        finishedPlaybackID = nil
        recordedPlaybackID = nil
        isLoadingAudio = false
        player.volume = Float(volume) * currentVolumeMultiplier
        let seconds = player.currentTime().seconds
        progress.update(
            position: seconds.isFinite ? max(0, seconds) : 0,
            duration: Double(current?.duration ?? 0)
        )
        observe(incomingItem, playbackID: playbackID)
        observePlayer()
        persistQueue()
        updateNowPlaying()
    }

    private func cancelCrossfade(resetIncoming: Bool) {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        isCrossfading = false
        player.volume = Float(volume) * currentVolumeMultiplier
        if resetIncoming {
            standbyPlayer.pause()
            standbyPlayer.seek(to: .zero)
            standbyPlayer.volume = 0
        }
    }

    private func clearItemObservers() {
        itemObservation?.invalidate()
        itemObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        endObserver = nil
        failureObserver = nil
    }

    private func observe(_ item: AVPlayerItem, playbackID id: UUID) {
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.playbackID == id, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.isLoadingAudio = false
                case .failed:
                    self.isLoadingAudio = false
                    self.cancelCrossfade(resetIncoming: true)
                    self.player.pause()
                    self.player.replaceCurrentItem(with: nil)
                    self.resourceLoader?.invalidate()
                    self.resourceLoader = nil
                    if UserDefaults.standard.bool(forKey: "muzza.autoSkipError") {
                        self.message = nil
                        self.next()
                    } else {
                        self.message = item.error?.localizedDescription ?? "The audio could not be played."
                    }
                default:
                    break
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playbackID == id, self.player.currentItem === item else { return }
                self.finishCurrentTrack(playbackID: id)
            }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in
                guard let self, self.playbackID == id, self.player.currentItem === item else { return }
                self.isLoadingAudio = false
                self.cancelCrossfade(resetIncoming: true)
                self.player.pause()
                self.player.replaceCurrentItem(with: nil)
                self.resourceLoader?.invalidate()
                self.resourceLoader = nil
                if UserDefaults.standard.bool(forKey: "muzza.autoSkipError") {
                    self.message = nil
                    self.next()
                } else {
                    self.message = error?.localizedDescription ?? "Playback stopped unexpectedly."
                }
            }
        }
    }

    private func observePlayer() {
        playerObservation?.invalidate()
        playerObservation = nil
        if let timeObserver, let timeObserverPlayer {
            timeObserverPlayer.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        timeObserverPlayer = nil
        let observedPlayer = player
        playerObservation = observedPlayer.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, self.player === observedPlayer else { return }
                self.isPlaying = player.timeControlStatus == .playing
                if self.isPlaying, self.recordedPlaybackID != self.playbackID, let item = self.current {
                    self.recordedPlaybackID = self.playbackID
                    self.record(item)
                }
                self.updateNowPlaying()
            }
        }
        timeObserver = observedPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, self.player === observedPlayer else { return }
                let seconds = time.seconds
                let position = seconds.isFinite ? max(0, seconds) : 0
                let metadataDuration = Double(self.current?.duration ?? 0)
                let streamDuration = observedPlayer.currentItem?.duration.seconds ?? 0
                let duration = metadataDuration > 0
                    ? metadataDuration
                    : (streamDuration.isFinite && streamDuration > 0 ? streamDuration : self.duration)
                self.progress.update(
                    position: duration > 0 ? min(position, duration) : position,
                    duration: duration
                )
                self.beginCrossfadeIfNeeded(position: position, duration: duration)
                self.skipSilenceIfNeeded(position: position)
                if metadataDuration > 0,
                   position >= metadataDuration - 0.1,
                   self.isPlaying, !self.isCrossfading {
                    self.finishCurrentTrack(playbackID: self.playbackID)
                }
                self.updateNowPlaying()
            }
        }
        timeObserverPlayer = observedPlayer
    }

    private func finishCurrentTrack(playbackID id: UUID) {
        guard playbackID == id, finishedPlaybackID != id, !isCrossfading else { return }
        finishedPlaybackID = id
        if sleepAtTrackEnd {
            cancelSleepTimer()
            pause()
        } else {
            next(finishedNaturally: true)
        }
    }

    private func record(_ item: MuzzaLiveItem) {
        guard !UserDefaults.standard.bool(forKey: "muzza.pauseListenHistory") else { return }
        let playedAt = Date()
        let playlistID = playlists.first(where: { $0.title == queueTitle })?.id
        playEvents.append(MuzzaPlayEvent(item: item, playlistID: playlistID, playedAt: playedAt))
        if playEvents.count > 2_000 {
            playEvents.removeFirst(playEvents.count - 2_000)
        }
        if let data = try? JSONEncoder().encode(playEvents) {
            UserDefaults.standard.set(data, forKey: Self.playEventsKey)
        }
        recentPlayedAt[item.id] = playedAt
        let timestampSnapshot = recentPlayedAt.reduce(into: [String: Double]()) { result, entry in
            result[entry.key] = entry.value.timeIntervalSince1970
        }
        if let data = try? JSONEncoder().encode(timestampSnapshot) {
            UserDefaults.standard.set(data, forKey: "muzza.recentPlayedAt")
        }
        if MuzzaLocalLibrary.isLocal(item) { return }
        recentRevision += 1
        Task {
            do {
                let response = try await MuzzaAPI.recordPlay(item)
                mergeRecent(response.recent)
            } catch {
                libraryError = error.localizedDescription
                message = "Could not save listening history: \(error.localizedDescription)"
            }
        }
    }

    private func configureAudioRouteObserver() {
        audioRouteObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard UserDefaults.standard.bool(forKey: "muzza.autoplayBluetooth"),
                  let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: rawReason) == .newDeviceAvailable,
                  AVAudioSession.sharedInstance().currentRoute.outputs.contains(where: {
                      [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
                  }) else { return }
            Task { @MainActor in
                guard let self, self.current != nil, !self.isPlaying else { return }
                self.resume()
            }
        }
    }

    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        remoteTargets.append((commands.playCommand, commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }))
        remoteTargets.append((commands.pauseCommand, commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }))
        remoteTargets.append((commands.nextTrackCommand, commands.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }))
        remoteTargets.append((commands.previousTrackCommand, commands.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }))
        remoteTargets.append((commands.changePlaybackPositionCommand, commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: event.positionTime) }
            return .success
        }))
    }

    private func updateNowPlaying() {
        guard let current else {
            nowPlayingArtworkTask?.cancel()
            nowPlayingArtworkTask = nil
            clearCoverPalette()
            nowPlayingArtworkKey = nil
            loadedNowPlayingArtworkKey = nil
            nowPlayingArtworkImage = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.subtitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        let artworkURL = URL(string: current.thumbnail)
        let artworkKey = artworkURL.map { "\(current.id)|\($0.absoluteString)" }
        if let artworkURL, artworkURL.scheme?.lowercased() == "https" {
            let cached = Self.nowPlayingArtworkCache.object(forKey: artworkURL.absoluteString as NSString)
            let image = cached ?? (loadedNowPlayingArtworkKey == artworkKey ? nowPlayingArtworkImage : nil)
            if let image {
                loadedNowPlayingArtworkKey = artworkKey
                nowPlayingArtworkImage = image
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        loadNowPlayingArtwork(for: current, url: artworkURL, key: artworkKey)
    }

    private func loadNowPlayingArtwork(for item: MuzzaLiveItem, url: URL?, key: String?) {
        guard let url, url.scheme?.lowercased() == "https", let key else {
            nowPlayingArtworkTask?.cancel()
            nowPlayingArtworkTask = nil
            clearCoverPalette()
            nowPlayingArtworkKey = nil
            loadedNowPlayingArtworkKey = nil
            nowPlayingArtworkImage = nil
            return
        }
        guard nowPlayingArtworkKey != key else { return }
        nowPlayingArtworkKey = key
        nowPlayingArtworkTask?.cancel()
        if coverPaletteArtworkKey != key {
            clearCoverPalette()
        }
        if let cached = Self.nowPlayingArtworkCache.object(forKey: url.absoluteString as NSString) {
            loadedNowPlayingArtworkKey = key
            nowPlayingArtworkImage = cached
            updateCoverPalette(from: cached, key: key, itemID: item.id)
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            return
        }
        nowPlayingArtworkTask = Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard !Task.isCancelled,
                      self.current?.id == item.id,
                      self.nowPlayingArtworkKey == key else { return }
                let decoding = Task.detached(priority: .utility) { () -> MuzzaDecodedArtwork? in
                    guard let image = UIImage(data: data) else { return nil }
                    guard !Task.isCancelled else { return nil }
                    return MuzzaDecodedArtwork(
                        image: image,
                        palette: image.cgImage.flatMap { Self.extractArtworkPalette(from: $0) }
                    )
                }
                let decoded = await withTaskCancellationHandler(
                    operation: { await decoding.value },
                    onCancel: { decoding.cancel() }
                )
                guard !Task.isCancelled,
                      self.current?.id == item.id,
                      self.nowPlayingArtworkKey == key,
                      let decoded else { return }
                let image = decoded.image
                Self.nowPlayingArtworkCache.setObject(image, forKey: url.absoluteString as NSString)
                self.loadedNowPlayingArtworkKey = key
                self.nowPlayingArtworkImage = image
                self.setCoverPalette(decoded.palette, key: key, itemID: item.id)
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            } catch {}
        }
    }

    func refreshDynamicAccentColor() {
        guard UserDefaults.standard.bool(forKey: "muzza.dynamicColorsFromCover"),
              let palette = coverPalette,
              let key = coverPaletteArtworkKey,
              let currentID = current?.id else { return }
        setCoverPalette(palette, key: key, itemID: currentID)
    }

    private func updateCoverPalette(from image: UIImage, key: String, itemID: String) {
        guard coverPaletteArtworkKey != key, let cgImage = image.cgImage else { return }
        coverPaletteArtworkKey = key
        coverPaletteTask?.cancel()
        coverPaletteTask = Task.detached(priority: .utility) { [weak self] in
            let palette = Self.extractArtworkPalette(from: cgImage)
            await MainActor.run {
                guard let self,
                      !Task.isCancelled,
                      self.current?.id == itemID,
                      self.loadedNowPlayingArtworkKey == key,
                      self.nowPlayingArtworkKey == key else { return }
                self.setCoverPalette(palette, key: key, itemID: itemID)
            }
        }
    }

    private func clearCoverPalette() {
        coverPaletteTask?.cancel()
        coverPaletteTask = nil
        coverPaletteArtworkKey = nil
        coverPalette = nil
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "muzza.dominantCoverColor")
        defaults.removeObject(forKey: "muzza.secondaryCoverColor")
    }

    private func setCoverPalette(_ palette: MuzzaCoverPalette?, key: String, itemID: String) {
        guard current?.id == itemID,
              loadedNowPlayingArtworkKey == key,
              nowPlayingArtworkKey == key else { return }
        coverPaletteArtworkKey = key
        coverPalette = palette
        let defaults = UserDefaults.standard
        if let palette {
            defaults.set(palette.seedHex, forKey: "muzza.dominantCoverColor")
            defaults.set(palette.secondaryHex, forKey: "muzza.secondaryCoverColor")
        } else {
            defaults.removeObject(forKey: "muzza.dominantCoverColor")
            defaults.removeObject(forKey: "muzza.secondaryCoverColor")
        }
    }

    nonisolated private static func extractArtworkPalette(from image: CGImage) -> MuzzaCoverPalette? {
        let width = 32
        let height = 32
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let buckets = pixels.withUnsafeMutableBytes { buffer -> [Int: MuzzaArtworkSwatch]? in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

            var buckets: [Int: MuzzaArtworkSwatch] = [:]
            for offset in stride(from: 0, to: buffer.count, by: 4) {
                let alpha = Int(buffer[offset + 3])
                guard alpha > 16 else { continue }
                let red = Int(buffer[offset])
                let green = Int(buffer[offset + 1])
                let blue = Int(buffer[offset + 2])
                let color = MuzzaArtworkRGB(
                    red: Double(red) / 255,
                    green: Double(green) / 255,
                    blue: Double(blue) / 255
                )
                guard color.brightness > 0.08, color.brightness < 0.98 else { continue }
                let key = ((red >> 4) << 8) | ((green >> 4) << 4) | (blue >> 4)
                buckets[key, default: MuzzaArtworkSwatch()].add(red: red, green: green, blue: blue)
            }
            return buckets
        }
        guard let buckets, !buckets.isEmpty else { return nil }
        let candidates = buckets.values.sorted { $0.score > $1.score }.map(\.color)
        guard var seed = candidates.first else { return nil }
        if seed.saturation < 0.12 {
            seed = MuzzaArtworkRGB(
                red: Double(0xED) / 255,
                green: Double(0x55) / 255,
                blue: Double(0x64) / 255
            )
        }
        let secondary = candidates.first {
            let hueDistance = abs(seed.hue - $0.hue)
            return min(hueDistance, 1 - hueDistance) > 0.08 && $0.saturation > 0.12
        } ?? candidates.dropFirst().first ?? seed
        return MuzzaCoverPalette(seedHex: seed.hex, secondaryHex: secondary.hex)
    }

    private var queuePersistenceEnabled: Bool {
        UserDefaults.standard.object(forKey: "muzza.persistentQueue") as? Bool ?? true
    }

    private func persistQueue() {
        guard queuePersistenceEnabled else { return }
        guard !queue.isEmpty else {
            UserDefaults.standard.removeObject(forKey: "muzza.queue")
            return
        }
        guard queue.indices.contains(queueIndex), queue.count == queueTokens.count,
              queue.count == originalQueue.count, originalQueue.count == originalTokens.count,
              Set(queueTokens) == Set(originalTokens) else {
            message = "The queue could not be saved."
            return
        }
        do {
            let data = try JSONEncoder().encode(MuzzaSavedQueue(
                items: queue,
                title: queueTitle,
                index: queueIndex,
                tokens: queueTokens,
                originalItems: originalQueue,
                originalTokens: originalTokens,
                shuffled: isShuffling,
                radioEndpoint: radioEndpoint,
                radioContinuation: radioContinuation
            ))
            UserDefaults.standard.set(data, forKey: "muzza.queue")
        } catch {
            message = "Could not save the queue: \(error.localizedDescription)"
        }
    }

    private func restoreQueue() {
        guard queuePersistenceEnabled, let data = UserDefaults.standard.data(forKey: "muzza.queue") else { return }
        do {
            let saved = try JSONDecoder().decode(MuzzaSavedQueue.self, from: data)
            guard saved.items.indices.contains(saved.index), saved.items.allSatisfy({ $0.kind == "song" }) else {
                throw MuzzaAPIError.requestFailed("The saved queue is invalid.")
            }
            queue = saved.items
            queueTitle = saved.title
            queueIndex = saved.index
            if let tokens = saved.tokens, let originals = saved.originalItems,
               let originalIDs = saved.originalTokens, let shuffled = saved.shuffled {
                guard tokens.count == saved.items.count, originalIDs.count == originals.count,
                      Set(tokens).count == tokens.count, Set(originalIDs).count == originalIDs.count,
                      Set(tokens) == Set(originalIDs) else {
                    throw MuzzaAPIError.requestFailed("The saved queue order is invalid.")
                }
                let originalByID = Dictionary(uniqueKeysWithValues: zip(originalIDs, originals))
                guard zip(tokens, saved.items).allSatisfy({ originalByID[$0.0] == $0.1 }) else {
                    throw MuzzaAPIError.requestFailed("The saved queue order is invalid.")
                }
                queueTokens = tokens
                originalQueue = originals
                originalTokens = originalIDs
                isShuffling = shuffled
                UserDefaults.standard.set(shuffled, forKey: "muzza.shuffle")
            } else if saved.tokens == nil && saved.originalItems == nil &&
                        saved.originalTokens == nil && saved.shuffled == nil {
                queueTokens = queue.map { _ in UUID() }
                originalQueue = queue
                originalTokens = queueTokens
                if isShuffling && !shuffleUpcoming() {
                    throw MuzzaAPIError.requestFailed("The saved queue could not be shuffled.")
                }
            } else {
                throw MuzzaAPIError.requestFailed("The saved queue order is incomplete.")
            }
            guard saved.radioContinuation == nil || saved.radioEndpoint != nil else {
                throw MuzzaAPIError.requestFailed("The saved radio queue is incomplete.")
            }
            radioEndpoint = saved.radioEndpoint
            radioContinuation = saved.radioContinuation
            hasRadioContinuation = saved.radioContinuation != nil
            current = queue[queueIndex]
        } catch {
            queue = []
            queueIndex = 0
            queueTokens = []
            originalQueue = []
            originalTokens = []
            current = nil
            cancelRadio()
            message = "Could not restore the queue: \(error.localizedDescription)"
        }
    }
}
