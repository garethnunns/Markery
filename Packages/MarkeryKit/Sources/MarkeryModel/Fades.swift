import Foundation

/// How something comes up at a marker and goes again: it fades in from the
/// marker, stays up for the marker's length, and fades out.
public struct Fades: Hashable, Sendable {
    /// Nil if nobody has said, which looks the same as none.
    public var fadeIn: Ticks?
    public var fadeOut: Ticks?
    /// At the same speed all the way, rather than eased at both ends.
    public var isLinear: Bool?

    public init(fadeIn: Ticks? = nil, fadeOut: Ticks? = nil, isLinear: Bool? = nil) {
        (self.fadeIn, self.fadeOut, self.isLinear) = (fadeIn, fadeOut, isLinear)
    }

    /// What a lane, a marker or a section says.
    public init(_ item: Item) {
        self.init(fadeIn: item[.fadeIn], fadeOut: item[.fadeOut], isLinear: item[.linear])
    }

    /// A marker's own, and its lane's for what it doesn't say.
    public func over(_ lane: Fades) -> Fades {
        Fades(
            fadeIn: fadeIn ?? lane.fadeIn, fadeOut: fadeOut ?? lane.fadeOut, isLinear: isLinear ?? lane.isLinear)
    }

    public var isNone: Bool { (fadeIn ?? Ticks(0)) == Ticks(0) && (fadeOut ?? Ticks(0)) == Ticks(0) }

    public func setting(_ change: Change) -> Change {
        change.setting(.fadeIn, fadeIn).setting(.fadeOut, fadeOut).setting(.linear, isLinear)
    }

    /// How far along something is, eased or not.
    public static func eased(_ place: Double, isLinear: Bool) -> Double {
        let place = min(max(0, place), 1)
        return isLinear ? place : place * place * (3 - 2 * place)
    }
}

/// How far up a lane is through a song, as the fewest places that say so: to
/// draw, or to be keyframes.
public struct Levels: Equatable, Sendable {
    public enum Curve: Sendable { case hold, linear, eased }

    public struct Key: Equatable, Sendable {
        public var time: Ticks
        /// 0 to 1.
        public var level: Double
        /// How it goes from here to the next.
        public var curve: Curve
    }

    public private(set) var keys: [Key] = []

    /// `least` is the shortest anything is up for: a frame. Two in the same one
    /// can't both be seen, so markers are at least that far apart.
    public init(_ markers: [(time: Ticks, length: Ticks, fades: Fades)], least: Ticks) {
        for marker in markers.sorted(by: { $0.time < $1.time }) {
            let start = marker.time
            let from = level(at: start)
            let curve: Curve = marker.fades.isLinear == true ? .linear : .eased
            let rise = max(marker.fades.fadeIn ?? Ticks(0), Ticks(0))
            let fall = max(marker.fades.fadeOut ?? Ticks(0), Ticks(0))
            // What's still going stops here, just before if this one jumps up.
            let last = rise > Ticks(0) ? start : start - least
            let level = level(at: last)
            let isGoing = keys.last.map { $0.time > last } ?? false
            while let end = keys.last, end.time >= start || end.time >= last && end.time > Ticks(0) {
                keys.removeLast()
            }
            if rise > Ticks(0) {
                keys.append(.init(time: start, level: from, curve: curve))
            } else if isGoing, let end = keys.last, end.curve != .hold, last > end.time {
                keys.append(.init(time: last, level: level, curve: .hold))
            } else if keys.isEmpty, start > Ticks(0) {
                keys.append(.init(time: Ticks(0), level: 0, curve: .hold))
            } else if let end = keys.indices.last {
                keys[end].curve = .hold
            }
            let up = start + rise
            let isInstant = fall == Ticks(0)
            let down = max(start + max(marker.length, Ticks(0)), isInstant ? up + least : up)
            if down > up {
                keys.append(.init(time: up, level: 1, curve: .hold))
            }
            if isInstant {
                keys.append(.init(time: down, level: 0, curve: .hold))
            } else {
                keys.append(.init(time: down, level: 1, curve: curve))
                keys.append(.init(time: down + fall, level: 0, curve: .hold))
            }
        }
    }

    public func level(at time: Ticks) -> Double {
        guard let place = keys.lastIndex(where: { $0.time <= time }) else { return 0 }
        let key = keys[place]
        guard place + 1 < keys.count, key.curve != .hold else { return key.level }
        let next = keys[place + 1]
        let along = Double((time - key.time).value) / Double(max(1, (next.time - key.time).value))
        return key.level + (next.level - key.level) * Fades.eased(along, isLinear: key.curve == .linear)
    }
}
