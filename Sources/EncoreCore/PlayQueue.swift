import Foundation

public enum RepeatMode: String, Codable, Sendable, CaseIterable { case off, all, one }

/// What plays next. `items` is the playing order; `original` is the order to go back to when shuffle is turned off.
public struct PlayQueue: Codable, Equatable, Sendable {
    public private(set) var items: [UUID] = []
    public private(set) var original: [UUID] = []
    public private(set) var index = 0
    public private(set) var shuffled = false
    public var repeatMode: RepeatMode = .off

    public init() {}

    public var current: UUID? { items.indices.contains(index) ? items[index] : nil }
    public var upNext: ArraySlice<UUID> { index + 1 < items.count ? items[(index + 1)...] : [] }

    public mutating func play(_ ids: [UUID], startingAt id: UUID? = nil, shuffle: Bool) {
        original = ids
        shuffled = shuffle
        if shuffle {
            let first = id ?? ids.randomElement()
            items = (first.map { [$0] } ?? []) + ids.filter { $0 != first }.shuffled()
            index = 0
        } else {
            items = ids
            index = id.flatMap { ids.firstIndex(of: $0) } ?? 0
        }
    }

    public mutating func setShuffle(_ on: Bool) {
        guard on != shuffled else { return }
        shuffled = on
        guard let cur = current else { return }
        if on {
            items = [cur] + items.enumerated().filter { $0.offset != index }.map(\.element).shuffled()
            index = 0
        } else {
            items = original
            index = items.firstIndex(of: cur) ?? 0
        }
    }

    /// Moves on. `auto`: the recording ended by itself, so repeat-one plays it again. False when the queue is over.
    public mutating func next(auto: Bool) -> Bool {
        guard !items.isEmpty else { return false }
        if auto, repeatMode == .one { return true }
        if index + 1 < items.count { index += 1; return true }
        guard repeatMode != .off else { return false }
        let last = items[index]
        if shuffled, items.count > 2 {
            // A fresh shuffle each time round, not starting with what just played.
            items.shuffle()
            if items[0] == last { items.swapAt(0, items.count - 1) }
        }
        index = 0
        return true
    }

    public mutating func previous() -> Bool {
        if index > 0 { index -= 1; return true }
        guard repeatMode != .off, !items.isEmpty else { return false }
        index = items.count - 1
        return true
    }

    public mutating func jump(toUpNext offset: Int) {
        let i = index + 1 + offset
        if items.indices.contains(i) { index = i }
    }

    private mutating func drop(_ id: UUID) {
        guard id != current else { return }
        if let i = items.firstIndex(of: id) { items.remove(at: i); if i < index { index -= 1 } }
        original.removeAll { $0 == id }
    }

    public mutating func playNext(_ id: UUID) {
        guard id != current else { return }
        drop(id)
        if items.isEmpty { items = [id]; original = [id]; index = 0; return }
        items.insert(id, at: index + 1)
        let at = current.flatMap { original.firstIndex(of: $0) }.map { $0 + 1 } ?? original.count
        original.insert(id, at: at)
    }

    public mutating func playLast(_ id: UUID) {
        guard id != current else { return }
        drop(id)
        items.append(id); original.append(id)
    }

    public mutating func removeUpNext(at offsets: IndexSet) {
        for id in offsets.map({ items[index + 1 + $0] }) { drop(id) }
    }

    public mutating func moveUpNext(from: IndexSet, to: Int) {
        var next = Array(upNext)
        let moving = from.map { next[$0] }
        let dest = to - from.filter { $0 < to }.count
        for i in from.sorted(by: >) { next.remove(at: i) }
        next.insert(contentsOf: moving, at: dest)
        items = Array(items[...index]) + next
        if !shuffled { original = items }
    }

    /// Takes a deleted recording out, wherever it is. True if it was the current one.
    public mutating func remove(_ id: UUID) -> Bool {
        let wasCurrent = current == id
        if !wasCurrent { drop(id); return false }
        items.remove(at: index)
        original.removeAll { $0 == id }
        if index >= items.count { index = 0 }
        return true
    }
}
