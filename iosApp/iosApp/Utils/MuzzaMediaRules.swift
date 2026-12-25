import Foundation

enum MuzzaAudioPreparationPurpose: Equatable {
    case playing
    case prefetch
}

struct MuzzaMediaIdentity: Hashable {
    let kind: String
    let id: String
    let params: String?
}

enum MuzzaMediaRules {
    static func mediaIdentity(kind: String, id: String, params: String?) -> MuzzaMediaIdentity {
        MuzzaMediaIdentity(kind: kind, id: id, params: kind == "genre" ? params : nil)
    }

    static func uniqueMediaItems<Item>(
        _ items: [Item],
        identity: (Item) -> MuzzaMediaIdentity
    ) -> [Item] {
        var seen = Set<MuzzaMediaIdentity>()
        return items.filter { seen.insert(identity($0)).inserted }
    }

    static func showsCollectionSectionTitles(kind: String, resourceID: String) -> Bool {
        switch kind {
        case "moodAndGenres":
            return true
        case "genre":
            return !["FEmusic_new_releases_videos", "FEmusic_new_releases_albums"].contains(resourceID)
        case "browse", "youtubeBrowse", "newReleases", "artistItems":
            return false
        default:
            return true
        }
    }

    static func isRepeatedAlbumTrack(
        firstTitle: String,
        firstArtists: [String],
        firstDuration: Int?,
        lastTitle: String,
        lastArtists: [String],
        lastDuration: Int?
    ) -> Bool {
        let normalizedFirstTitle = firstTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedLastTitle = lastTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedFirstTitle.isEmpty,
              normalizedFirstTitle.compare(
                normalizedLastTitle,
                options: [.caseInsensitive, .diacriticInsensitive]
              ) == .orderedSame else { return false }

        let firstArtistSet = Set(firstArtists.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty })
        let lastArtistSet = Set(lastArtists.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty })
        guard !firstArtistSet.isEmpty, firstArtistSet == lastArtistSet else { return false }
        if let firstDuration, let lastDuration, abs(firstDuration - lastDuration) > 2 {
            return false
        }
        return true
    }

    static func albumArtists<Artist>(
        explicit: [Artist]?,
        trackArtists: [[Artist]],
        key: (Artist) -> String
    ) -> [Artist] {
        let uniqueExplicit = unique(explicit ?? [], key: key)
        if !uniqueExplicit.isEmpty { return uniqueExplicit }

        let credits = trackArtists.filter { !$0.isEmpty }
        guard let first = credits.first else { return [] }
        let commonKeys = credits.dropFirst().map { Set($0.map(key)) }
        let shared = first.filter { artist in
            commonKeys.allSatisfy { $0.contains(key(artist)) }
        }
        return unique(shared.isEmpty ? first : shared, key: key)
    }

    static func searchMatches(
        query: String,
        title: String,
        subtitle: String,
        credits: [String] = []
    ) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return ([title, subtitle] + credits).contains {
            $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    static func topItems<Item>(
        from items: [Item],
        id: (Item) -> String?,
        title: (Item) -> String,
        limit: Int = 5
    ) -> [(item: Item, count: Int)] {
        var counts: [String: Int] = [:]
        var firstItems: [String: Item] = [:]
        for item in items {
            guard let key = id(item), !key.isEmpty else { continue }
            counts[key, default: 0] += 1
            if firstItems[key] == nil { firstItems[key] = item }
        }
        return counts.compactMap { key, count in
            firstItems[key].map { (item: $0, count: count) }
        }
        .sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            let titleOrder = title($0.item).localizedCaseInsensitiveCompare(title($1.item))
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return (id($0.item) ?? "") < (id($1.item) ?? "")
        }
        .prefix(max(0, limit))
        .map { $0 }
    }

    static func topRanked<Item>(
        _ items: [Item],
        count: (Item) -> Int,
        title: (Item) -> String,
        id: (Item) -> String,
        limit: Int = 5
    ) -> [Item] {
        let maximum = max(0, limit)
        var best: [Item] = []
        for item in items {
            let index = best.firstIndex { current in
                if count(item) != count(current) { return count(item) > count(current) }
                let order = title(item).localizedCaseInsensitiveCompare(title(current))
                if order != .orderedSame { return order == .orderedAscending }
                return id(item) < id(current)
            } ?? best.count
            if index < maximum {
                best.insert(item, at: index)
                if best.count > maximum { best.removeLast() }
            }
        }
        return best
    }

    static func listeningPlaylistID(
        id: String,
        kind: String,
        playlists: [(id: String, kind: String, playlistID: String?)]
    ) -> String? {
        guard ["playlist", "localPlaylist"].contains(kind), !id.isEmpty else { return nil }
        func normalized(_ value: String) -> String {
            kind == "playlist" && value.hasPrefix("VL") ? String(value.dropFirst(2)) : value
        }
        let target = normalized(id)
        guard !target.isEmpty else { return nil }
        return playlists.first {
            $0.kind == kind &&
                (normalized($0.id) == target || ($0.playlistID.map(normalized) ?? "") == target)
        }?.id ?? target
    }

    static func crossfadeGains(progress: Double) -> (outgoing: Double, incoming: Double) {
        let bounded = min(max(progress.isFinite ? progress : 0, 0), 1)
        if bounded == 0 { return (1, 0) }
        if bounded == 1 { return (0, 1) }
        let angle = bounded * .pi / 2
        return (cos(angle), sin(angle))
    }

    static func crossfadeDuration(seconds: Int) -> Double {
        Double(min(max(seconds, 0), 12))
    }

    static func isValidCachedFile(indexedSize: Int64, fileSize: Int64?) -> Bool {
        guard let fileSize else { return false }
        return indexedSize > 0 && fileSize == indexedSize
    }

    static func shouldCachePreparedAudio(purpose: MuzzaAudioPreparationPurpose) -> Bool {
        purpose == .playing
    }

    static func alignRadioQueue<Item>(
        items: [Item],
        currentID: String?,
        excludedIDs: Set<String> = [],
        preferredIndex: Int?,
        id: (Item) -> String
    ) -> (items: [Item], index: Int)? {
        let preferredID = preferredIndex.flatMap { index in
            items.indices.contains(index) ? id(items[index]) : nil
        }
        var seen = Set<String>()
        let filtered = items.filter { item in
            let itemID = id(item)
            return !itemID.isEmpty && !excludedIDs.contains(itemID) && seen.insert(itemID).inserted
        }
        guard !filtered.isEmpty else { return nil }

        let index: Int
        if let currentID, let match = filtered.firstIndex(where: { id($0) == currentID }) {
            index = match
        } else if let preferredID, let match = filtered.firstIndex(where: { id($0) == preferredID }) {
            index = match
        } else {
            index = 0
        }
        return (filtered, index)
    }

    private static func unique<Item>(_ items: [Item], key: (Item) -> String) -> [Item] {
        var seen = Set<String>()
        return items.filter { seen.insert(key($0)).inserted }
    }
}
