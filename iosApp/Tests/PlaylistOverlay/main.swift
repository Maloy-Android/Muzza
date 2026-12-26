import Foundation

struct Track: Codable, Equatable {
    let id: String
    let title: String
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func testStore() throws {
    guard CommandLine.arguments.count == 2 else {
        fputs("Provide a new test directory\n", stderr)
        exit(1)
    }
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    guard !FileManager.default.fileExists(atPath: directory.path) else {
        fputs("Test directory already exists\n", stderr)
        exit(1)
    }
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = MuzzaPlaylistOverlayStore<Track>(directory: directory)
    let first = Track(id: "one", title: "First")
    let second = Track(id: "two", title: "Second")
    let empty = try store.items(for: "PL1")
    expect(empty.isEmpty, "missing playlist")
    let added = try store.append(first, to: "VLPL1", isDuplicate: { $0.id == first.id })
    expect(added, "first addition")
    let duplicate = try store.append(first, to: "PL1", isDuplicate: { $0.id == first.id })
    expect(!duplicate, "duplicate")
    let addedSecond = try store.append(second, to: "PL1", isDuplicate: { $0.id == second.id })
    expect(addedSecond, "second addition")
    let allowedDuplicate = try store.append(first, to: "PL1", isDuplicate: { _ in false })
    expect(allowedDuplicate, "explicitly allowed duplicate")
    let reopened = MuzzaPlaylistOverlayStore<Track>(directory: directory)
    let restored = try reopened.items(for: "PL1")
    let other = try reopened.items(for: "PL2")
    expect(restored == [first, second, first], "persistent ordered duplicates and canonical ID")
    let merged = MuzzaPlaylistOverlayRules.merge([first], additions: restored)
    expect(merged == [first, first, second, first], "original and allowed duplicate additions remain distinct")
    expect(other.isEmpty, "playlist isolation")

    let file = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first!
    try Data("invalid".utf8).write(to: file)
    do {
        _ = try reopened.append(first, to: "PL1", isDuplicate: { $0.id == first.id })
        expect(false, "corrupt data must not be overwritten")
    } catch {}
    let retained = try Data(contentsOf: file)
    expect(retained == Data("invalid".utf8), "corrupt file is retained")
    print("Playlist overlay tests passed")
}

func testRules() {
    expect(MuzzaPlaylistOverlayRules.usesLocalOverlay(kind: "playlist", isEditable: true, canSync: false),
           "editable remote playlist without server access uses overlay")
    expect(MuzzaPlaylistOverlayRules.usesLocalOverlay(kind: "playlist", isEditable: false, canSync: true),
           "non-editable remote playlist uses overlay")
    expect(!MuzzaPlaylistOverlayRules.usesLocalOverlay(kind: "playlist", isEditable: true, canSync: true),
           "editable signed-in remote playlist uses existing path")
    expect(!MuzzaPlaylistOverlayRules.usesLocalOverlay(kind: "localPlaylist", isEditable: true, canSync: false),
           "local playlist uses existing path")
    expect(!MuzzaPlaylistOverlayRules.needsCompletePlayback(kind: "playlist", radio: false, hasVisibleAdditions: false),
           "ordinary playlist keeps fast playback")
    expect(MuzzaPlaylistOverlayRules.needsCompletePlayback(kind: "playlist", radio: false, hasVisibleAdditions: true),
           "playlist with additions loads all pages")
    expect(!MuzzaPlaylistOverlayRules.needsCompletePlayback(kind: "playlist", radio: true, hasVisibleAdditions: true),
           "radio does not load all pages")
    expect(!MuzzaPlaylistOverlayRules.needsCompletePlayback(kind: "album", radio: false, hasVisibleAdditions: true),
           "other collections do not load all pages")

    var scan = MuzzaPlaylistDuplicateScan(trackID: "target")
    expect(scan.consume(trackIDs: ["first"], continuation: "page2") == .next("page2"), "first page")
    expect(scan.consume(trackIDs: ["target"], continuation: nil) == .found, "duplicate on later page")

    var complete = MuzzaPlaylistDuplicateScan(trackID: "target")
    expect(complete.consume(trackIDs: ["first"], continuation: "page2") == .next("page2"), "next page")
    expect(complete.consume(trackIDs: ["last"], continuation: nil) == .complete, "complete absent")

    var loop = MuzzaPlaylistDuplicateScan(trackID: "target")
    expect(loop.consume(trackIDs: [], continuation: "a") == .next("a"), "loop first token")
    expect(loop.consume(trackIDs: [], continuation: "b") == .next("b"), "loop second token")
    expect(loop.consume(trackIDs: [], continuation: "a") == .invalid, "repeated continuation")
    var empty = MuzzaPlaylistDuplicateScan(trackID: "target")
    expect(empty.consume(trackIDs: [], continuation: "") == .invalid, "empty continuation")

    var batch = MuzzaPlaylistDuplicateScan(trackID: "target")
    expect(batch.consume(trackIDs: ["target"], continuation: "page2", stopWhenFound: false) == .next("page2"),
           "batch snapshot continues after finding the first duplicate")
    expect(batch.consume(trackIDs: ["last"], continuation: nil, stopWhenFound: false) == .complete,
           "batch snapshot completes")

    let capturedAt = Date(timeIntervalSince1970: 100)
    let session = MuzzaPlaylistAddSession()
    session.save(
        trackIDs: ["first", "last"], playlistID: "PL1", params: nil, scope: "account",
        capturedAt: capturedAt, capturedUptime: 100
    )
    expect(session.trackIDs(playlistID: "PL1", params: nil, scope: "account", now: capturedAt.addingTimeInterval(10), uptime: 110)
           == Set(["first", "last"]), "snapshot reused within a batch")
    expect(session.trackIDs(playlistID: "PL1", params: nil, scope: "account", now: capturedAt.addingTimeInterval(31), uptime: 131)
           == nil, "expired snapshot is not reused")
    expect(session.trackIDs(playlistID: "PL1", params: nil, scope: "other", now: capturedAt, uptime: 100) == nil,
           "snapshot is scoped to account")
    expect(session.trackIDs(playlistID: "PL2", params: nil, scope: "account", now: capturedAt, uptime: 100) == nil,
           "snapshot is scoped to playlist")
    expect(session.trackIDs(playlistID: "PL1", params: "other", scope: "account", now: capturedAt, uptime: 100) == nil,
           "snapshot is scoped to route")
    expect(session.trackIDs(playlistID: "PL1", params: nil, scope: "account", now: capturedAt.addingTimeInterval(-1), uptime: 101) == nil,
           "clock rollback invalidates snapshot")
    expect(session.trackIDs(playlistID: "PL1", params: nil, scope: "account", now: capturedAt.addingTimeInterval(10), uptime: 131) == nil,
           "elapsed time prevents reuse after clock rollback")
}

do {
    testRules()
    try testStore()
} catch {
    fputs("FAIL: \(error)\n", stderr)
    exit(1)
}
