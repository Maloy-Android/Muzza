import Foundation

enum MuzzaPlaylistDuplicateScanResult: Equatable {
    case found
    case complete
    case next(String)
    case invalid
}

struct MuzzaPlaylistDuplicateScan {
    let trackID: String
    private var seenTokens: Set<String> = []

    init(trackID: String) {
        self.trackID = trackID
    }

    mutating func consume(
        trackIDs: [String], continuation: String?, stopWhenFound: Bool = true
    ) -> MuzzaPlaylistDuplicateScanResult {
        if stopWhenFound && trackIDs.contains(trackID) { return .found }
        guard let continuation else { return .complete }
        guard !continuation.isEmpty, seenTokens.insert(continuation).inserted else { return .invalid }
        return .next(continuation)
    }
}

enum MuzzaPlaylistOverlayRules {
    static func usesLocalOverlay(kind: String, isEditable: Bool?, canSync: Bool) -> Bool {
        kind == "playlist" && (isEditable != true || !canSync)
    }

    static func merge<Item>(_ original: [Item], additions: [Item]) -> [Item] {
        original + additions
    }

    static func needsCompletePlayback(kind: String, radio: Bool, hasVisibleAdditions: Bool) -> Bool {
        kind == "playlist" && !radio && hasVisibleAdditions
    }
}

final class MuzzaPlaylistAddSession {
    private struct Snapshot {
        let playlistID: String
        let params: String?
        let scope: String?
        let trackIDs: Set<String>
        let capturedAt: Date
        let capturedUptime: TimeInterval
    }

    private var snapshot: Snapshot?

    func trackIDs(
        playlistID: String, params: String?, scope: String?, now: Date = Date(),
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Set<String>? {
        guard let snapshot, snapshot.playlistID == playlistID, snapshot.params == params,
              snapshot.scope == scope else { return nil }
        let age = now.timeIntervalSince(snapshot.capturedAt)
        let elapsed = uptime - snapshot.capturedUptime
        guard age >= 0, age <= 30, elapsed >= 0, elapsed <= 30 else { return nil }
        return snapshot.trackIDs
    }

    func save(
        trackIDs: Set<String>, playlistID: String, params: String?, scope: String?, capturedAt: Date,
        capturedUptime: TimeInterval
    ) {
        snapshot = Snapshot(
            playlistID: playlistID, params: params, scope: scope, trackIDs: trackIDs,
            capturedAt: capturedAt, capturedUptime: capturedUptime
        )
    }
}

struct MuzzaPlaylistOverlayStore<Item: Codable> {
    let directory: URL

    static func canonicalID(_ id: String) -> String {
        id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
    }

    private func url(for id: String) -> URL {
        let key = Data(Self.canonicalID(id).utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        return directory.appendingPathComponent(key + ".json")
    }

    func items(for id: String) throws -> [Item] {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Item].self, from: Data(contentsOf: url))
    }

    func append(_ item: Item, to id: String, isDuplicate: (Item) -> Bool) throws -> Bool {
        var stored = try items(for: id)
        guard !stored.contains(where: isDuplicate) else { return false }
        stored.append(item)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(stored).write(
            to: url(for: id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        return true
    }
}
