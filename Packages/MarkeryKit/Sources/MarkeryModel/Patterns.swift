import Foundation

/// A stretch of a lane whose hits come round again and again: a kick, or a bass
/// line. The first time is ordinary markers, and the repeats are worked out
/// from them, so changing one changes them all.
public struct Pattern: Identifiable, Hashable, Sendable {
    public let id: String
    public var lane: String
    public var time: Ticks
    /// Of one time round. Another's is the same as the one it plays.
    public var length: Ticks
    /// Where it stops, which can be part way round.
    public var end: Ticks
    /// The pattern this one plays again, after a break.
    public var plays: String?

    public init(id: String, lane: String, time: Ticks, length: Ticks, end: Ticks, plays: String? = nil) {
        (self.id, self.lane, self.time, self.length) = (id, lane, time, length)
        (self.end, self.plays) = (end, plays)
    }

    /// Nil if it doesn't say enough to be one.
    public init?(_ item: Item) {
        guard let lane = item[.lane], let time = item[.time], let end = item[.end], end > time else { return nil }
        let plays = item[.pattern]
        let length = item[.length] ?? Ticks(0)
        guard plays != nil || length >= Self.shortest else { return nil }
        self.init(id: item.id, lane: lane, time: time, length: length, end: end, plays: plays)
    }

    public func setting(_ change: Change) -> Change {
        change.setting(.lane, lane).setting(.time, time).setting(.length, plays == nil ? length : nil)
            .setting(.end, end).setting(.pattern, plays)
    }

    /// With all its times put somewhere else, by whatever moves the rest.
    public func moved(_ move: (Ticks) -> Ticks) -> Pattern {
        var new = self
        new.time = max(Ticks(0), move(time))
        new.length = max(Self.shortest, move(time + length) - move(time))
        new.end = max(new.time + Self.shortest, move(end))
        return new
    }

    public static let shortest = Ticks(seconds: 0.02)
    /// More than anybody could want, so that a mistake can't fill the memory.
    static let most = 10_000
}

/// Those of a track that can be used: ones that play another have its length.
public struct Patterns: Sendable {
    public private(set) var all: [Pattern] = []
    private let grid: TempoMap

    public init(_ patterns: [Pattern], _ grid: TempoMap) {
        self.grid = grid
        let firsts = Dictionary(patterns.filter { $0.plays == nil }.map { ($0.id, $0) }) { first, _ in first }
        all = patterns.compactMap { pattern in
            guard let plays = pattern.plays else { return pattern }
            // its first may not have synced yet
            guard let first = firsts[plays] else { return nil }
            var pattern = pattern
            (pattern.length, pattern.lane) = (first.length, first.lane)
            return pattern
        }.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
    }

    public init(of track: String, in project: Project, _ grid: TempoMap) {
        self.init(project.all(.pattern, of: .track, track).compactMap(Pattern.init), grid)
    }

    public subscript(id: String) -> Pattern? { all.first { $0.id == id } }

    /// The one whose hits it plays.
    public func first(of pattern: Pattern) -> Pattern { pattern.plays.flatMap { self[$0] } ?? pattern }

    /// It and the others that play the same.
    public func family(of pattern: Pattern) -> [Pattern] {
        let first = first(of: pattern).id
        return all.filter { $0.id == first || $0.plays == first }
    }

    private func beats(_ time: Ticks) -> Double { grid.quarters(at: time.seconds) }
    private func time(_ beats: Double) -> Ticks { Ticks(seconds: grid.seconds(atQuarter: beats)) }

    /// How many quarter notes one time round is.
    private func round(_ pattern: Pattern) -> Double {
        let first = first(of: pattern)
        return max(0.001, beats(first.time + first.length) - beats(first.time))
    }

    /// Where each time round starts, counted in beats so that it stays with a
    /// tempo that changes.
    public func rounds(of pattern: Pattern) -> [Ticks] {
        let (start, round) = (beats(pattern.time), round(pattern))
        let last = pattern.end - Ticks(seconds: 0.001)
        var found: [Ticks] = []
        while found.count < Pattern.most {
            let time = found.isEmpty ? pattern.time : time(start + Double(found.count) * round)
            guard time < last else { break }
            found.append(time)
        }
        return found
    }

    /// Where it would stop after so many times round.
    public func end(of pattern: Pattern, after count: Double) -> Ticks {
        time(beats(pattern.time) + count * round(pattern))
    }

    /// The end of whichever time round is nearest to a moment.
    public func roundEnd(near moment: Ticks, of pattern: Pattern) -> Ticks {
        end(of: pattern, after: max(1, ((beats(moment) - beats(pattern.time)) / round(pattern)).rounded()))
    }

    /// Where in the first time round a moment is, for one that's in a repeat.
    public func original(of time: Ticks, in pattern: Pattern) -> Ticks {
        let first = first(of: pattern)
        let hair = Ticks(seconds: 0.0005)
        guard let start = rounds(of: pattern).last(where: { $0 <= time + hair }) else { return time }
        if start == first.time { return time }
        return max(Ticks(0), self.time(beats(first.time) + beats(time) - beats(start)))
    }

    public struct Hit: Sendable {
        /// The marker it's another of.
        public var marker: String
        public var pattern: String
        public var time: Ticks
        public var length: Ticks?
    }

    /// All but the first time round, which is the markers themselves.
    public func repeats(of markers: [(id: String, lane: String, time: Ticks, length: Ticks?)]) -> [Hit] {
        var hits: [Hit] = []
        // a marker on the line at the end is the next one's, a hair early or not
        let hair = Ticks(seconds: 0.0005)
        for pattern in all {
            let first = first(of: pattern)
            let own = markers.filter {
                $0.lane == first.lane && $0.time >= first.time - hair && $0.time < first.time + first.length - hair
            }
            guard !own.isEmpty else { continue }
            let from = beats(first.time)
            for (place, start) in rounds(of: pattern).enumerated() where place > 0 || pattern.plays != nil {
                let along = beats(start) - from
                for marker in own {
                    let time = max(Ticks(0), time(beats(marker.time) + along))
                    guard time < pattern.end - hair else { continue }
                    var hit = Hit(marker: marker.id, pattern: pattern.id, time: time)
                    if let length = marker.length {
                        let end = self.time(beats(marker.time + length) + along)
                        hit.length = max(Ticks(0), min(end, pattern.end) - time)
                    }
                    hits.append(hit)
                    if hits.count >= Pattern.most { return hits }
                }
            }
        }
        return hits.sorted { ($0.time, $0.marker) < ($1.time, $1.marker) }
    }
}

extension Project {
    /// How long a hit in a cue stack is up, if nobody has said: half a beat.
    public static func usualHit(at time: Ticks, _ grid: TempoMap) -> Ticks {
        FadeLength.beats(0.5).time(at: grid.bpm(at: time.seconds))
    }

    /// A track's markers as they're played: where, and for how long, with the
    /// repeats of any patterns after them.
    public func played(in track: String) -> [(marker: Item, time: Ticks, length: Ticks?)] {
        let grid = TempoMap(all(.tempo, of: .track, track).compactMap(Tempo.init))
        let markers = all(.marker, of: .track, track).compactMap { item in
            item[.time].map { (marker: item, time: $0, length: length(of: item, at: $0, grid)) }
        }
        let repeats = Patterns(of: track, in: self, grid).repeats(
            of: markers.map { ($0.marker.id, $0.marker[.lane] ?? "", $0.time, $0.length) })
        return markers + repeats.compactMap { hit in self[hit.marker].map { ($0, hit.time, hit.length) } }
    }

    /// How long a marker is up. All hits in a cue stack go off again.
    public func length(of marker: Item, at time: Ticks, _ grid: TempoMap) -> Ticks? {
        marker[.length]
            ?? (marker[.lane].flatMap { self[$0] }?[.holds] == .hits ? Self.usualHit(at: time, grid) : nil)
    }
}
