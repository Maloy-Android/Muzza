import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func testContentRangeValidation() {
    let range = MuzzaResourceLoader.parseContentRange("bytes 5-9/30")
    expect(range?.start == 5 && range?.total == 30, "valid byte range")
    expect(MuzzaResourceLoader.parseContentRange("items 5-9/30") == nil, "invalid range unit")
    expect(MuzzaResourceLoader.parseContentRange("bytes 9-5/30") == nil, "reversed range")
    expect(MuzzaResourceLoader.parseContentRange("bytes 5-30/30") == nil, "range beyond total")
    expect(MuzzaResourceLoader.parseContentRange("bytes 0-4/*") == nil, "unknown total")
    expect(MuzzaResourceLoader.parseContentRange("bytes 0-/30") == nil, "missing range end")
}

func testMediaHosts() {
    expect(MuzzaResourceLoader.isAllowed(URL(string: "https://r1.googlevideo.com/audio")!), "Google video host")
    expect(MuzzaResourceLoader.isAllowed(URL(string: "https://www.youtube.com/audio")!), "YouTube host")
    expect(!MuzzaResourceLoader.isAllowed(URL(string: "http://r1.googlevideo.com/audio")!), "insecure scheme")
    expect(!MuzzaResourceLoader.isAllowed(URL(string: "https://googlevideo.com.example.org/audio")!), "lookalike host")
    expect(!MuzzaResourceLoader.isAllowed(URL(string: "https://user:pass@googlevideo.com/audio")!), "URL credentials")
    expect(!MuzzaResourceLoader.isAllowed(URL(string: "https://googlevideo.com:8443/audio")!), "unexpected port")
}

func testLyricsParser() throws {
    let lyrics = "[00:02.50][00:05.25]Second\n[0:01.2]First\n[00:04:125]Third\n[00:99.00]Invalid"
    let lines = try MuzzaLyricsParser.parse(lyrics)
    expect(lines.map(\.text) == ["First", "Second", "Third", "Second"], "lyric ordering and repeated lines")
    expect(lines.map(\.time) == [1.2, 2.5, 4.125, 5.25], "lyric timestamp precision")
    let plain = try MuzzaLyricsParser.parse("A line without timestamps")
    expect(plain.isEmpty, "plain lyrics")
}

func testCookieSelection() throws {
    func cookie(_ name: String, _ value: String, domain: String, path: String = "/") -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: path])!
    }
    let url = URL(string: "https://music.youtube.com/youtubei/v1/")!
    let cookies = [
        cookie("SAPISID", "broad", domain: ".youtube.com"),
        cookie("SAPISID", "specific", domain: "music.youtube.com", path: "/youtubei"),
        cookie("SID", "session", domain: ".youtube.com"),
        cookie("OTHER", "ignored", domain: ".example.org")
    ]
    let header = try MuzzaCookieFilter.header(from: cookies, for: url)
    expect(header.contains("SAPISID=specific"), "most specific YouTube cookie")
    expect(header.contains("SID=session"), "YouTube session cookie")
    expect(!header.contains("broad") && !header.contains("OTHER"), "unrelated and duplicate cookies excluded")
    do {
        _ = try MuzzaCookieFilter.header(from: [cookies[2]], for: url)
        expect(false, "missing authentication cookie")
    } catch MuzzaCookieError.missingSession {
    }
}

func testDownloadFilenamesStayInTheDownloadDirectory() {
    expect(MuzzaDownloadStore.isSafeFilename("12345678-1234-1234-1234-123456789abc.m4a"), "valid download name")
    expect(!MuzzaDownloadStore.isSafeFilename("../12345678-1234-1234-1234-123456789abc.m4a"), "path traversal")
    expect(!MuzzaDownloadStore.isSafeFilename("12345678-1234-1234-1234-123456789abc.mp3"), "unexpected extension")
}

func testQueueRules() {
    expect(MuzzaQueueRules.nextIndex(current: 1, count: 3, repeatMode: .off, automatic: true) == 2, "next song")
    expect(MuzzaQueueRules.nextIndex(current: 2, count: 3, repeatMode: .off, automatic: true) == nil, "queue end")
    expect(MuzzaQueueRules.nextIndex(current: 2, count: 3, repeatMode: .all, automatic: true) == 0, "repeat queue")
    expect(MuzzaQueueRules.nextIndex(current: 1, count: 3, repeatMode: .one, automatic: true) == 1, "repeat song")
    expect(MuzzaQueueRules.nextIndex(current: 1, count: 3, repeatMode: .one, automatic: false) == 2, "manual skip")
    expect(MuzzaQueueRules.previousIndex(current: 0, count: 3, repeatMode: .all) == 2, "previous wraps")
    expect(MuzzaQueueRules.nextIndex(current: 0, count: 0, repeatMode: .all, automatic: true) == nil, "empty queue")
    let order = MuzzaQueueRules.shuffleUpcoming([0, 1, 2, 3], currentIndex: 1)
    expect(order?.prefix(2).elementsEqual([0, 1]) == true, "shuffle keeps played items")
    expect(Set(order ?? []) == Set([0, 1, 2, 3]), "shuffle keeps every queue item")
    expect(MuzzaQueueRules.indexAfterRemoving(current: 2, count: 4, indices: IndexSet(integer: 0)) == 1, "removing before current")
    expect(MuzzaQueueRules.indexAfterRemoving(current: 1, count: 4, indices: IndexSet(integer: 1)) == 1, "removing current selects next")
    expect(MuzzaQueueRules.indexAfterRemoving(current: 2, count: 3, indices: IndexSet(integer: 2)) == 1, "removing last selects previous")
    expect(MuzzaQueueRules.indexAfterRemoving(current: 0, count: 1, indices: IndexSet(integer: 0)) == nil, "removing all items")
    expect(
        MuzzaQueueRules.indexAfterRemoving(current: 2, count: 5, indices: IndexSet([0, 2])) == 1,
        "removing current and an earlier item selects the next survivor"
    )

    let duplicates = [
        (id: "same", title: "first copy"),
        (id: "same", title: "second copy"),
        (id: "other", title: "other song")
    ]
    let shuffled = MuzzaQueueRules.shuffledQueue(duplicates)
    expect(Set(shuffled.tokens).count == duplicates.count, "shuffled duplicate tracks have distinct queue identities")
    expect(Set(shuffled.tokens) == Set(shuffled.originalTokens), "shuffled queue preserves its original identities")
    for index in duplicates.indices {
        guard let shuffledIndex = shuffled.tokens.firstIndex(of: shuffled.originalTokens[index]) else {
            expect(false, "shuffled entry retains its original identity")
            return
        }
        expect(shuffled.items[shuffledIndex].title == duplicates[index].title, "shuffled identity follows its exact track")
    }

    var reorderedTokens = shuffled.tokens
    var reorderedItems = shuffled.items
    reorderedTokens.swapAt(0, 2)
    reorderedItems.swapAt(0, 2)
    let removedToken = shuffled.originalTokens[1]
    let currentToken = shuffled.originalTokens[0]
    let offsets = MuzzaQueueRules.removalOffsets(for: removedToken, in: reorderedTokens)
    guard let removedIndex = offsets.first, let currentIndex = reorderedTokens.firstIndex(of: currentToken) else {
        expect(false, "reordered entries remain addressable")
        return
    }
    expect(reorderedItems[removedIndex].title == "second copy", "removal targets the selected duplicate after reordering")
    let newCurrentIndex = MuzzaQueueRules.indexAfterRemoving(
        current: currentIndex, count: reorderedTokens.count, indices: offsets
    )
    reorderedTokens.remove(at: removedIndex)
    expect(
        newCurrentIndex.map { reorderedTokens.indices.contains($0) && reorderedTokens[$0] == currentToken } == true,
        "removing another duplicate preserves the playing entry"
    )
    expect(
        MuzzaQueueRules.removalOffsets(for: removedToken, in: reorderedTokens).isEmpty,
        "a stale removal cannot remove a different entry"
    )

    expect(
        MuzzaQueueRules.radioTitle(for: "Song 100%", format: "Radio by \"%@\"") == "Radio by \"Song 100%\"",
        "radio title formats the source without interpreting its percent signs"
    )
    expect(
        MuzzaQueueRules.radioTitle(for: "Альбом", format: "Радио по \"%@\"") == "Радио по \"Альбом\"",
        "radio title supports a localized source format"
    )

    let request = MuzzaRadioRequestSnapshot(queueIdentity: UUID(), queueRevision: 4, requestID: UUID())
    let changedQueue = MuzzaRadioRequestSnapshot(
        queueIdentity: request.queueIdentity, queueRevision: 5, requestID: request.requestID
    )
    let replacedQueue = MuzzaRadioRequestSnapshot(
        queueIdentity: UUID(), queueRevision: 4, requestID: request.requestID
    )
    let replacedRequest = MuzzaRadioRequestSnapshot(
        queueIdentity: request.queueIdentity, queueRevision: 4, requestID: UUID()
    )
    expect(
        MuzzaQueueRules.radioResponseState(requested: request, current: request, isCancelled: false) == .ready,
        "an unchanged radio request may update the queue title"
    )
    expect(
        MuzzaQueueRules.radioResponseState(requested: request, current: changedQueue, isCancelled: false) == .queueChanged,
        "a changed queue rejects an old radio response"
    )
    expect(
        MuzzaQueueRules.radioResponseState(requested: request, current: replacedQueue, isCancelled: false) == .superseded,
        "a replacement queue rejects an old radio response"
    )
    expect(
        MuzzaQueueRules.radioResponseState(requested: request, current: replacedRequest, isCancelled: false) == .superseded,
        "a newer radio request supersedes the older response"
    )
    expect(
        MuzzaQueueRules.radioResponseState(requested: request, current: request, isCancelled: true) == .superseded,
        "cancelled radio responses cannot rename the queue"
    )
}

func testMediaRules() {
    let genres = [
        MuzzaMediaRules.mediaIdentity(kind: "genre", id: "shared", params: "rock"),
        MuzzaMediaRules.mediaIdentity(kind: "genre", id: "shared", params: "jazz"),
        MuzzaMediaRules.mediaIdentity(kind: "genre", id: "shared", params: "rock")
    ]
    expect(
        MuzzaMediaRules.uniqueMediaItems(genres, identity: { $0 }) == Array(genres.prefix(2)),
        "genres sharing a browse ID retain distinct parameters and remove exact duplicates"
    )
    expect(
        MuzzaMediaRules.mediaIdentity(kind: "song", id: "one", params: "a")
            == MuzzaMediaRules.mediaIdentity(kind: "song", id: "one", params: "b"),
        "song deduplication remains based on song identity"
    )
    for kind in ["artist", "album", "playlist", "moodAndGenres", "genre"] {
        expect(
            MuzzaMediaRules.showsCollectionSectionTitles(kind: kind, resourceID: "mood"),
            "\(kind) displays collection section titles"
        )
    }
    for kind in ["browse", "youtubeBrowse", "newReleases", "artistItems"] {
        expect(
            !MuzzaMediaRules.showsCollectionSectionTitles(kind: kind, resourceID: "home"),
            "\(kind) hides ordinary browse section titles"
        )
    }
    expect(
        !MuzzaMediaRules.showsCollectionSectionTitles(kind: "genre", resourceID: "FEmusic_new_releases_videos"),
        "new video browse does not show mood section titles"
    )
    let tracks = [
        ["Main artist", "Track one feature"],
        ["Main artist", "Track two feature"],
        ["Main artist"]
    ]
    let albumArtists = MuzzaMediaRules.albumArtists(
        explicit: Optional<[String]>.none,
        trackArtists: tracks,
        key: { $0 }
    )
    expect(albumArtists == ["Main artist"], "album fallback excludes track-specific features")
    expect(
        MuzzaMediaRules.albumArtists(
            explicit: ["Album artist"],
            trackArtists: tracks,
            key: { $0 }
        ) == ["Album artist"],
        "explicit album artists take precedence"
    )
    expect(
        MuzzaMediaRules.searchMatches(
            query: " cafe ",
            title: "Café session",
            subtitle: "Live",
            credits: ["Guest"]
        ),
        "playlist search matches diacritic-insensitive titles"
    )
    expect(
        !MuzzaMediaRules.searchMatches(query: "missing", title: "Song", subtitle: "Artist"),
        "playlist search excludes non-matching songs"
    )
    expect(
        MuzzaMediaRules.isRepeatedAlbumTrack(
            firstTitle: " First Track ",
            firstArtists: ["Artist"],
            firstDuration: nil,
            lastTitle: "first track",
            lastArtists: ["Artist"],
            lastDuration: 241
        ),
        "album pagination duplicate is removed when optional duration metadata is missing"
    )
    expect(
        !MuzzaMediaRules.isRepeatedAlbumTrack(
            firstTitle: "First Track",
            firstArtists: ["Artist"],
            firstDuration: 200,
            lastTitle: "First Track",
            lastArtists: ["Artist"],
            lastDuration: 240
        ),
        "same-title album tracks with different durations are retained"
    )
    let ranking = MuzzaMediaRules.topItems(
        from: ["b", "a", "a", "c"],
        id: { $0 },
        title: { $0 }
    )
    expect(ranking.map(\.item) == ["a", "b", "c"], "top item ranking counts plays and sorts ties")
    expect(ranking.map(\.count) == [2, 1, 1], "top item ranking exposes play counts")
    let aggregated: [(id: String, count: Int)] = [
        ("z", 1), ("B", 2), ("a", 2), ("d", 1), ("c", 1), ("e", 1), ("f", 1)
    ]
    let ranked = MuzzaMediaRules.topRanked(
        aggregated, count: { $0.count }, title: { $0.id }, id: { $0.id }
    )
    let expanded = aggregated.flatMap { entry in Array(repeating: entry.id, count: entry.count) }
    let previousRanking = MuzzaMediaRules.topItems(from: expanded, id: { $0 }, title: { $0 })
    expect(ranked.map(\.id) == previousRanking.map(\.item), "aggregated ranking retains localized tie order")
    expect(
        MuzzaMediaRules.topRanked(aggregated, count: { $0.count }, title: { $0.id }, id: { $0.id }, limit: 0).isEmpty,
        "aggregated ranking honors an empty limit"
    )
    let playlists: [(id: String, kind: String, playlistID: String?)] = [
        (id: "PL-one", kind: "playlist", playlistID: "PL-one"),
        (id: "local-one", kind: "localPlaylist", playlistID: nil)
    ]
    expect(
        MuzzaMediaRules.listeningPlaylistID(id: "VLPL-one", kind: "playlist", playlists: playlists) == "PL-one",
        "listening uses the exact saved playlist despite its browse prefix"
    )
    expect(
        MuzzaMediaRules.listeningPlaylistID(id: "local-one", kind: "localPlaylist", playlists: playlists) == "local-one",
        "local playlist listening keeps its identifier"
    )
    expect(
        MuzzaMediaRules.listeningPlaylistID(id: "album", kind: "album", playlists: playlists) == nil,
        "albums are not treated as playlists"
    )
    let start = MuzzaMediaRules.crossfadeGains(progress: 0)
    let middle = MuzzaMediaRules.crossfadeGains(progress: 0.5)
    let end = MuzzaMediaRules.crossfadeGains(progress: 1)
    expect(start.outgoing == 1 && start.incoming == 0, "crossfade begins on outgoing track")
    expect(abs(middle.outgoing - middle.incoming) < 0.0001, "crossfade uses equal-power midpoint")
    expect(end.outgoing == 0 && end.incoming == 1, "crossfade ends on incoming track")
    expect(MuzzaMediaRules.crossfadeDuration(seconds: 99) == 12, "crossfade duration is capped")
    expect(MuzzaMediaRules.isValidCachedFile(indexedSize: 64, fileSize: 64), "intact cache entry is reused")
    expect(!MuzzaMediaRules.isValidCachedFile(indexedSize: 64, fileSize: 31), "partial cache entry is invalidated")
    expect(!MuzzaMediaRules.isValidCachedFile(indexedSize: 64, fileSize: nil), "missing cache file is invalidated")
    expect(MuzzaMediaRules.shouldCachePreparedAudio(purpose: .playing), "playing audio keeps cache behavior")
    expect(!MuzzaMediaRules.shouldCachePreparedAudio(purpose: .prefetch), "prefetched audio is not cached")
    let radio = MuzzaMediaRules.alignRadioQueue(
        items: ["collection-first", "radio-a", "radio-a", "radio-b"],
        currentID: nil,
        excludedIDs: ["collection-first"],
        preferredIndex: 3,
        id: { $0 }
    )
    expect(radio?.items == ["radio-a", "radio-b"], "collection radio excludes and deduplicates collection seed")
    expect(radio?.index == 1, "collection radio aligns preferred radio index")
    let radioWithoutSeed = MuzzaMediaRules.alignRadioQueue(
        items: ["radio-a", "radio-b"], currentID: nil, preferredIndex: 1, id: { $0 }
    )
    expect(
        radioWithoutSeed?.items == ["radio-a", "radio-b"] && radioWithoutSeed?.index == 1,
        "a collection without a seed track can still start radio"
    )
}

testContentRangeValidation()
testMediaHosts()
testDownloadFilenamesStayInTheDownloadDirectory()
testQueueRules()
testMediaRules()
do {
    try testLyricsParser()
    try testCookieSelection()
} catch {
    fputs("FAIL: \(error.localizedDescription)\n", stderr)
    exit(1)
}
print("iOS media, lyrics, and cookie checks passed.")
