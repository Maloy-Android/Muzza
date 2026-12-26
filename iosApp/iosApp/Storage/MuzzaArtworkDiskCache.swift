import Foundation

final class MuzzaArtworkDiskCache {
    let directory: URL

    private static let lock = NSLock()
    static let limitKey = "muzza.artworkCacheLimitBytes"
    private static let defaultLimit = Int64.max
    private let defaults: UserDefaults
    private let files = FileManager.default
    private let generationLock = NSLock()
    private var clearGeneration: UInt64 = 0

    static let shared = MuzzaArtworkDiskCache(directory: FileManager.default.urls(
        for: .cachesDirectory, in: .userDomainMask
    )[0].appendingPathComponent("Artwork", isDirectory: true))

    init(directory: URL, defaults: UserDefaults = .standard) {
        self.directory = directory
        self.defaults = defaults
    }

    // Run the throwing disk operations off the main actor, for example in Task.detached.
    var limitBytes: Int64 {
        guard let value = defaults.object(forKey: Self.limitKey) as? NSNumber,
              value.int64Value >= 0 else { return Self.defaultLimit }
        return value.int64Value
    }

    func sizeBytes() throws -> Int64 {
        try locked { try entries().reduce(Int64(0)) { total, entry in
            let (sum, overflow) = total.addingReportingOverflow(entry.size)
            guard !overflow else { throw CacheError.invalidSize }
            return sum
        } }
    }

    func clear() throws {
        try locked {
            generationLock.lock()
            clearGeneration &+= 1
            generationLock.unlock()
            for entry in try entries() {
                try files.removeItem(at: entry.url)
            }
        }
    }

    var generation: UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return clearGeneration
    }

    func isCurrent(generation: UInt64) -> Bool {
        self.generation == generation
    }

    func setLimitBytes(_ limit: Int64) throws {
        guard limit >= 0 else { throw CacheError.invalidLimit }
        try locked {
            defaults.set(NSNumber(value: limit), forKey: Self.limitKey)
            try trim(to: limit)
        }
    }

    private enum CacheError: Error {
        case invalidLimit, invalidSize, invalidDirectory
    }

    private struct Entry {
        let url: URL
        let size: Int64
        let modified: Date
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try body()
    }

    private func fileURL(for url: URL) -> URL {
        var hash: UInt64 = 14695981039346656037
        for byte in url.absoluteString.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return directory.appendingPathComponent(String(hash, radix: 16))
    }

    private func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) { return true }
        if error.domain == NSPOSIXErrorDomain && error.code == 2 { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error { return isMissing(underlying) }
        return false
    }

    // Do not follow a symlink in place of the cache directory or any of its entries.
    private func directoryExists() throws -> Bool {
        do {
            let attributes = try files.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw CacheError.invalidDirectory
            }
            return true
        } catch {
            if isMissing(error) { return false }
            throw error
        }
    }

    private func entries() throws -> [Entry] {
        guard try directoryExists() else { return [] }
        return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).compactMap { url in
            let attributes = try files.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
            guard let size = attributes[.size] as? NSNumber, size.int64Value >= 0,
                  let modified = attributes[.modificationDate] as? Date else { throw CacheError.invalidSize }
            return Entry(url: url, size: size.int64Value, modified: modified)
        }
    }

    private func trim(to limit: Int64) throws {
        guard limit != Int64.max else { return }
        let sorted = try entries().sorted {
            $0.modified == $1.modified ? $0.url.lastPathComponent < $1.url.lastPathComponent : $0.modified < $1.modified
        }
        var total: Int64 = 0
        for entry in sorted {
            let (sum, overflow) = total.addingReportingOverflow(entry.size)
            guard !overflow else { throw CacheError.invalidSize }
            total = sum
        }
        for entry in sorted where total > limit {
            try files.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    func read(_ url: URL) -> Data? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return locked {
            guard !withUnsafeCurrentTask(body: { $0?.isCancelled ?? false }) else { return nil }
            do {
                guard try directoryExists() else { return nil }
                let file = fileURL(for: url)
                let attributes = try files.attributesOfItem(atPath: file.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
                return try Data(contentsOf: file)
            } catch {
                if !isMissing(error) { NSLog("Artwork cache read failed: %@", error.localizedDescription) }
                return nil
            }
        }
    }

    func write(_ data: Data, for url: URL, generation: UInt64? = nil) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        locked {
            guard !withUnsafeCurrentTask(body: { $0?.isCancelled ?? false }) else { return }
            guard generation.map({ isCurrent(generation: $0) }) ?? true else { return }
            do {
                let file = fileURL(for: url)
                let limit = limitBytes
                if limit == 0 || Int64(data.count) > limit {
                    guard try directoryExists() else { return }
                    do { try files.removeItem(at: file) } catch {
                        if !isMissing(error) { throw error }
                    }
                } else {
                    if try !directoryExists() {
                        try files.createDirectory(at: directory, withIntermediateDirectories: true)
                    }
                    do {
                        let attributes = try files.attributesOfItem(atPath: file.path)
                        guard attributes[.type] as? FileAttributeType == .typeRegular else {
                            throw CacheError.invalidDirectory
                        }
                    } catch {
                        if !isMissing(error) { throw error }
                    }
                    try data.write(to: file, options: .atomic)
                }
                try trim(to: limit)
            } catch {
                NSLog("Artwork cache write failed: %@", error.localizedDescription)
            }
        }
    }
}
