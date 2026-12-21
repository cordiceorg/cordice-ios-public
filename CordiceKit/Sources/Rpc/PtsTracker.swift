import Foundation

/// `pts` gap detection — the same algorithm as cordice-server/crates/cordice-rpc/src/pts.rs and
/// cordice-web/src/api/pts.ts:
///
/// - `local + count == pts` → apply, then apply buffered updates that now fit;
/// - `local + count >  pts` → already applied (duplicate) → drop;
/// - `local + count <  pts` → gap: buffer and wait `gapWait` for the missing updates
///   (pushes can be reordered); if the gap persists, call getDifference(local) and
///   `reset(to:)` with its result.
public struct PtsTracker<Item> {
    /// How long a gap may stay open before getDifference is called (seconds).
    public static var gapWait: TimeInterval { 0.5 }

    private struct Pending {
        var pts: Int64
        var count: Int64
        var item: Item
    }

    public private(set) var pts: Int64
    private var pending: [Pending] = []
    private var gapSince: TimeInterval?

    public init(pts: Int64) {
        self.pts = pts
    }

    public var hasGap: Bool { gapSince != nil }

    /// Feeds one pushed update; returns the updates to apply now, in order.
    public mutating func push(pts newPts: Int64, count: Int32, item: Item, now: TimeInterval = PtsClock.now()) -> [Item] {
        let count = Int64(count)
        if count <= 0 { return [item] } // not sequenced (typing, presence…)
        let expected = pts + count
        if newPts < expected { return [] } // duplicate
        if newPts > expected {
            if !pending.contains(where: { $0.pts == newPts }) {
                pending.append(Pending(pts: newPts, count: count, item: item))
                pending.sort { $0.pts < $1.pts }
            }
            if gapSince == nil { gapSince = now }
            return []
        }
        pts = newPts
        var out = [item]
        drain(into: &out)
        return out
    }

    /// True when a gap has been open for at least `gapWait`.
    public func needsDifference(now: TimeInterval = PtsClock.now()) -> Bool {
        guard let since = gapSince else { return false }
        return now - since >= Self.gapWait
    }

    /// After applying a getDifference result that ends at `newPts`: drops buffered
    /// updates it covered and returns those that follow it directly.
    public mutating func reset(to newPts: Int64, now: TimeInterval = PtsClock.now()) -> [Item] {
        if newPts > pts { pts = newPts }
        gapSince = nil
        var out: [Item] = []
        drain(into: &out)
        if !pending.isEmpty { gapSince = now }
        return out
    }

    private mutating func drain(into out: inout [Item]) {
        while let first = pending.first {
            if first.pts <= pts {
                pending.removeFirst() // covered by what was applied
            } else if pts + first.count == first.pts {
                pending.removeFirst()
                pts = first.pts
                out.append(first.item)
            } else {
                break
            }
        }
        if pending.isEmpty { gapSince = nil }
    }
}

extension PtsTracker: Sendable where Item: Sendable {}

/// Monotonic seconds (not wall clock: a clock change must not open or close gaps).
public enum PtsClock {
    public static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}
