import AVFoundation
import Foundation

enum MuzzaDownloadError: LocalizedError {
    case invalidURL
    case invalidFilename
    case unavailableDirectory
    case invalidResponse
    case incompleteFile
    case missingFile
    case cleanupFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "The download URL is invalid."
        case .invalidFilename: return "The downloaded audio has an invalid filename."
        case .unavailableDirectory: return "The download directory is unavailable."
        case .invalidResponse: return "The audio server did not return a complete download."
        case .incompleteFile: return "The audio download is incomplete."
        case .missingFile: return "The downloaded audio file is missing."
        case .cleanupFailed(let message): return "Could not remove an invalid download: \(message)"
        }
    }
}

private final class MuzzaDownloadDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let destination = request.url, MuzzaResourceLoader.isAllowed(destination) else {
            completionHandler(nil)
            return
        }
        var redirected = request
        if response.url?.host?.lowercased() != destination.host?.lowercased() {
            redirected.setValue(nil, forHTTPHeaderField: "Cookie")
            redirected.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(redirected)
    }
}

enum MuzzaDownloadStore {
    static func isSafeFilename(_ filename: String) -> Bool {
        guard filename.hasSuffix(".m4a"), filename == URL(fileURLWithPath: filename).lastPathComponent else {
            return false
        }
        let stem = String(filename.dropLast(4))
        guard let id = UUID(uuidString: stem) else { return false }
        return id.uuidString.lowercased() == stem
    }

    static func fileURL(for filename: String) throws -> URL {
        guard isSafeFilename(filename) else { throw MuzzaDownloadError.invalidFilename }
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw MuzzaDownloadError.unavailableDirectory
        }
        return base.appendingPathComponent("Muzza", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }

    static func download(url: URL, headers: [String: String], expectedLength: Int64?) async throws -> String {
        guard MuzzaResourceLoader.isAllowed(url) else { throw MuzzaDownloadError.invalidURL }
        guard !headers.keys.contains(where: { $0.lowercased() == "range" }) else {
            throw MuzzaDownloadError.invalidResponse
        }
        let hasRange = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.contains(where: { $0.name.lowercased() == "range" }) == true
        if hasRange {
            guard let expectedLength, expectedLength > 0 else { throw MuzzaDownloadError.invalidResponse }
        }
        let delegate = MuzzaDownloadDelegate()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (temporary, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let finalURL = http.url, MuzzaResourceLoader.isAllowed(finalURL) else {
            throw MuzzaDownloadError.invalidResponse
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: temporary.path)
        guard let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0 else {
            throw MuzzaDownloadError.incompleteFile
        }
        if response.expectedContentLength > 0 && size != response.expectedContentLength {
            throw MuzzaDownloadError.incompleteFile
        }
        if let expectedLength, expectedLength > 0, size != expectedLength {
            throw MuzzaDownloadError.incompleteFile
        }
        let filename = UUID().uuidString.lowercased() + ".m4a"
        let destination = try fileURL(for: filename)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.moveItem(at: temporary, to: destination)
        do {
            let asset = AVURLAsset(url: destination)
            let playable = try await asset.load(.isPlayable)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard playable && !audioTracks.isEmpty else { throw MuzzaDownloadError.invalidResponse }
        } catch {
            do {
                try FileManager.default.removeItem(at: destination)
            } catch let cleanupError {
                throw MuzzaDownloadError.cleanupFailed(cleanupError.localizedDescription)
            }
            throw error
        }
        return filename
    }

    static func existingFileURL(for filename: String) throws -> URL {
        let url = try fileURL(for: filename)
        guard FileManager.default.fileExists(atPath: url.path) else { throw MuzzaDownloadError.missingFile }
        return url
    }

    static func removeFileIfPresent(_ filename: String) throws {
        let url = try fileURL(for: filename)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

// Keeps recently played tracks on disk so they replay offline; backs the "Cached" auto playlist.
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

    static var totalSize: Int64 { index.values.reduce(0) { $0 + $1.size } }

    static func cachedURL(for id: String) -> URL? {
        guard var entry = index[id], let url = fileURL(id), FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        entry.lastUsed = Date().timeIntervalSince1970
        index[id] = entry
        return url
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
