import Foundation

func expect(_ condition: Bool, _ message: String) {
    guard condition else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func expectThrows(_ message: String, _ operation: () throws -> Void) {
    do {
        try operation()
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    } catch { }
}

func testArtworkCache() throws {
    guard CommandLine.arguments.count == 2 else {
        fputs("Provide a new test directory\n", stderr)
        exit(1)
    }
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let files = FileManager.default
    guard !files.fileExists(atPath: root.path) else {
        fputs("Test directory already exists\n", stderr)
        exit(1)
    }
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let suite = "ArtworkCacheTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let directory = root.appendingPathComponent("cache", isDirectory: true)
    let cache = MuzzaArtworkDiskCache(directory: directory, defaults: defaults)
    let first = URL(string: "https://example.com/cover.jpg")!
    let second = URL(string: "https://example.com/other.jpg")!
    let data = Data([1, 2, 3])
    expect(cache.limitBytes == Int64.max, "cache has no default limit")
    expect(try cache.sizeBytes() == 0, "missing directory size")
    try cache.clear()
    expect(cache.read(first) == nil, "missing entry")
    try cache.setLimitBytes(0)
    cache.write(data, for: first)
    expect(!files.fileExists(atPath: directory.path), "disabled cache does not create directory")
    try cache.setLimitBytes(Int64.max)
    cache.write(data, for: first)
    cache.write(data, for: second)
    expect(try cache.sizeBytes() == 6, "unlimited cache retains both entries")
    expect(cache.read(first) == data && cache.read(second) == data, "unlimited cache restores artwork")
    try cache.clear()
    try cache.setLimitBytes(250 * 1024 * 1024)
    let legacyFile = directory.appendingPathComponent("f416ef6a9221dfd2")
    try data.write(to: legacyFile)
    expect(cache.read(first) == data, "read existing disk cache entry")
    cache.write(data, for: first)
    expect(cache.read(first) == data, "read written entry")
    expect(cache.read(second) == nil, "different URL")
    let initialFiles = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    expect(initialFiles.count == 1 && initialFiles[0] == legacyFile, "reuse existing disk cache filename")
    cache.write(Data([4]), for: first)
    expect(cache.read(first) == Data([4]), "replace entry")

    try cache.setLimitBytes(4)
    expect(MuzzaArtworkDiskCache(directory: directory, defaults: defaults).limitBytes == 4, "persist limit")
    cache.write(data, for: second)
    expect(try cache.sizeBytes() == 4, "size counts replacement and new entry")
    try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: legacyFile.path)
    try cache.setLimitBytes(3)
    expect(cache.read(first) == nil && cache.read(second) == data, "evict oldest on limit change")
    cache.write(Data(repeating: 9, count: 4), for: first)
    expect(cache.read(first) == nil && cache.read(second) == data, "oversized write preserves other entries")
    let remaining = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: remaining[0].path)
    cache.write(Data([8]), for: first)
    expect(cache.read(first) == Data([8]) && cache.read(second) == nil, "evict oldest on write")
    expectThrows("negative limit rejected") { try cache.setLimitBytes(-1) }
    expect(cache.limitBytes == 3, "invalid limit not persisted")

    let outside = root.appendingPathComponent("user-artwork")
    try data.write(to: outside)
    let nested = directory.appendingPathComponent("nested", isDirectory: true)
    try files.createDirectory(at: nested, withIntermediateDirectories: true)
    let nestedFile = nested.appendingPathComponent("music")
    try data.write(to: nestedFile)
    let link = directory.appendingPathComponent("link")
    try files.createSymbolicLink(at: link, withDestinationURL: outside)
    try cache.setLimitBytes(0)
    let zeroSize = try cache.sizeBytes()
    expect(cache.limitBytes == 0 && zeroSize == 0, "zero clears cache")
    cache.write(data, for: first)
    cache.write(Data(), for: second)
    expect(try cache.sizeBytes() == 0 && cache.read(first) == nil && cache.read(second) == nil, "zero disables all writes")
    let outsideData = try Data(contentsOf: outside)
    let nestedData = try Data(contentsOf: nestedFile)
    expect(outsideData == data && nestedData == data, "clear does not follow links or enter directories")
    try cache.setLimitBytes(3)
    cache.write(data, for: first)
    expect(cache.read(first) == data, "writes resume after zero limit")
    try cache.clear()
    expect(try cache.sizeBytes() == 0, "clear removes entries")
    let beforeClear = cache.generation
    try cache.clear()
    expect(!cache.isCurrent(generation: beforeClear), "clear invalidates outstanding loads")
    cache.write(data, for: first, generation: beforeClear)
    expect(cache.read(first) == nil, "pre-clear load cannot repopulate cache")
    cache.write(data, for: first, generation: cache.generation)
    expect(cache.read(first) == data, "post-clear load can populate cache")
    try cache.clear()
    cache.write(data, for: outside)
    expect(try cache.sizeBytes() == 0, "local URL is not cached")

    try files.createSymbolicLink(at: legacyFile, withDestinationURL: outside)
    expect(cache.read(first) == nil, "do not read symlink")
    cache.write(Data([7]), for: first)
    expect(try Data(contentsOf: outside) == data, "do not write through symlink")
    try files.removeItem(at: legacyFile)

    let invalidDirectory = root.appendingPathComponent("not-a-directory")
    try data.write(to: invalidDirectory)
    let invalidCache = MuzzaArtworkDiskCache(directory: invalidDirectory, defaults: defaults)
    expectThrows("size errors are surfaced") { _ = try invalidCache.sizeBytes() }
    expectThrows("clear errors are surfaced") { try invalidCache.clear() }
    expectThrows("limit trim errors are surfaced") { try invalidCache.setLimitBytes(3) }
    let linkedDirectory = root.appendingPathComponent("linked-cache")
    try files.createSymbolicLink(at: linkedDirectory, withDestinationURL: nested)
    let linkedCache = MuzzaArtworkDiskCache(directory: linkedDirectory, defaults: defaults)
    expectThrows("reject symlink cache directory") { try linkedCache.clear() }
    expect(try Data(contentsOf: nestedFile) == data, "symlink directory target remains untouched")

    try cache.setLimitBytes(16)
    DispatchQueue.concurrentPerform(iterations: 100) { index in
        let url = URL(string: "https://example.com/\(index % 8)")!
        cache.write(Data(repeating: UInt8(index), count: 4), for: url)
        _ = cache.read(url)
        if index % 17 == 0 { try? cache.clear() }
        if index % 19 == 0 { try? cache.setLimitBytes(16) }
    }
    expect(try cache.sizeBytes() <= 16, "concurrent operations honor limit")
    try cache.clear()
    expect(try cache.sizeBytes() == 0, "clear after concurrent operations")
    print("Artwork disk cache tests passed")
}

do {
    try testArtworkCache()
} catch {
    fputs("FAIL: \(error)\n", stderr)
    exit(1)
}
