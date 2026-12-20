import Foundation

enum MuzzaRepeatMode: String, Codable {
    case off
    case all
    case one
}

struct MuzzaRadioRequestSnapshot {
    let queueIdentity: UUID
    let queueRevision: Int
    let requestID: UUID
}

enum MuzzaRadioResponseState: Equatable {
    case ready
    case queueChanged
    case superseded
}

enum MuzzaQueueRules {
    static func nextIndex(current: Int, count: Int, repeatMode: MuzzaRepeatMode, automatic: Bool) -> Int? {
        guard current >= 0, current < count else { return nil }
        if automatic && repeatMode == .one { return current }
        if current + 1 < count { return current + 1 }
        return repeatMode == .all ? 0 : nil
    }

    static func previousIndex(current: Int, count: Int, repeatMode: MuzzaRepeatMode) -> Int? {
        guard current >= 0, current < count else { return nil }
        if current > 0 { return current - 1 }
        return repeatMode == .all ? count - 1 : nil
    }

    static func shuffleUpcoming<T>(_ values: [T], currentIndex: Int) -> [T]? {
        guard values.indices.contains(currentIndex) else { return nil }
        let played = Array(values.prefix(currentIndex + 1))
        var upcoming = Array(values.dropFirst(currentIndex + 1))
        upcoming.shuffle()
        return played + upcoming
    }

    static func shuffledQueue<T>(_ items: [T]) -> (items: [T], tokens: [UUID], originalTokens: [UUID]) {
        let tokens = items.map { _ in UUID() }
        let shuffled = Array(zip(items, tokens)).shuffled()
        return (shuffled.map(\.0), shuffled.map(\.1), tokens)
    }

    static func removalOffsets(for token: UUID, in tokens: [UUID]) -> IndexSet {
        guard let index = tokens.firstIndex(of: token) else { return IndexSet() }
        return IndexSet(integer: index)
    }

    static func indexAfterRemoving(current: Int, count: Int, indices: IndexSet) -> Int? {
        guard current >= 0, current < count, indices.allSatisfy({ $0 >= 0 && $0 < count }) else { return nil }
        let next = (current..<count).first { !indices.contains($0) }
        let previous = (0..<current).reversed().first { !indices.contains($0) }
        guard let survivor = next ?? previous else { return nil }
        return survivor - indices.filter { $0 < survivor }.count
    }

    static func radioTitle(
        for source: String,
        format: String = NSLocalizedString("Radio by \"%@\"", comment: "Radio queue title")
    ) -> String {
        String.localizedStringWithFormat(format, source)
    }

    static func radioResponseState(
        requested: MuzzaRadioRequestSnapshot,
        current: MuzzaRadioRequestSnapshot,
        isCancelled: Bool
    ) -> MuzzaRadioResponseState {
        guard !isCancelled, requested.queueIdentity == current.queueIdentity,
              requested.requestID == current.requestID else { return .superseded }
        return requested.queueRevision == current.queueRevision ? .ready : .queueChanged
    }
}
