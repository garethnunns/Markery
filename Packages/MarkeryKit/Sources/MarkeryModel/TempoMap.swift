import Foundation

/// Where the tempo is set, or changes.
public struct Tempo: Identifiable, Equatable, Sendable {
    public struct Signature: Equatable, Sendable {
        public var beats: Int
        /// The note that's a beat: 4 for a quarter note, 8 for an eighth.
        public var unit: Int
        public init(_ beats: Int, _ unit: Int) { (self.beats, self.unit) = (beats, unit) }
        public static let units = [1, 2, 4, 8, 16, 32]
        var isValid: Bool { (1...99).contains(beats) && Self.units.contains(unit) }
        /// How many quarter notes a beat is.
        var quarters: Double { 4 / Double(unit) }
    }

    public static let range = 10.0...999.0

    public let id: String
    public var time: Ticks
    /// Quarter notes a minute, whatever the time signature.
    public var bpm: Double
    /// Moves steadily to the next one's tempo, rather than changing there.
    public var ramps: Bool
    /// Starts a new bar. Without one, the beats carry on from before.
    public var signature: Signature?

    public init(id: String, time: Ticks, bpm: Double, ramps: Bool = false, signature: Signature? = nil) {
        (self.id, self.time, self.bpm, self.ramps, self.signature) = (id, time, bpm, ramps, signature)
    }

    /// Nil without a time and a tempo that make sense.
    public init?(_ item: Item) {
        guard let time = item[.time], let bpm = item[.bpm], Self.range.contains(bpm) else { return nil }
        let signature = item[.beats].map { Signature($0, item[.unit] ?? 4) }
        self.init(
            id: item.id, time: time, bpm: bpm, ramps: item[.ramp] == true,
            signature: signature?.isValid == true ? signature : nil)
    }

    /// What to write for it.
    public func setting(_ change: Change) -> Change {
        change.setting(.time, time).setting(.bpm, bpm).setting(.ramp, ramps ? true : nil)
            .setting(.beats, signature?.beats).setting(.unit, signature?.unit)
    }
}

/// A track's beat grid, worked out from its tempos. Before the first of them it
/// carries on backwards at the same speed.
public struct TempoMap: Equatable, Sendable {
    /// How far apart lines are.
    public enum Step: Equatable, Sendable {
        case bars(Int)
        /// Parts of a beat: 1 is the beats, 2 is halves.
        case beats(Int)
    }

    public struct Line: Equatable, Sendable {
        public let seconds: Double
        /// From 1, or 0 and below before the first tempo.
        public let bar: Int
        public let isBar: Bool
        public let isBeat: Bool
    }

    private struct Segment: Equatable {
        let start: Double
        /// Endless for the last.
        let length: Double
        let bpm: Double
        let end: Double
        let signature: Tempo.Signature
        /// How many beats and bars there have been: the beats since the last time
        /// signature, and the bars before that.
        let beat: Double
        let bar: Int

        func quarters(_ time: Double) -> Double {
            if time <= 0 || bpm == end { return bpm * time / 60 }
            return (bpm * time + (end - bpm) * time * time / (2 * length)) / 60
        }

        func time(_ quarters: Double) -> Double {
            if quarters <= 0 || bpm == end { return quarters * 60 / bpm }
            let (speed, distance) = ((end - bpm) / (2 * length), quarters * 60)
            return 2 * distance / (bpm + max(0, bpm * bpm + 4 * speed * distance).squareRoot())
        }

        func beat(at seconds: Double) -> Double { beat + quarters(seconds - start) / signature.quarters }
        func seconds(at beat: Double) -> Double { start + time((beat - self.beat) * signature.quarters) }
    }

    public let points: [Tempo]
    private let segments: [Segment]

    public init(_ points: [Tempo] = []) {
        self.points = points.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
        var segments: [Segment] = []
        for (i, point) in self.points.enumerated() {
            let next = i + 1 < self.points.count ? self.points[i + 1] : nil
            let start = point.time.seconds
            let length = next.map { $0.time.seconds - start } ?? .infinity
            var (beat, bar) = (0.0, 0)
            if let last = segments.last {
                beat = last.beat(at: start)
                bar = last.bar
                // Times are whole ticks, so one put on a beat is a hair off it.
                if abs(beat - beat.rounded()) < 0.0005 { beat = beat.rounded() }
                if point.signature != nil {
                    // a bar that's cut short is still a bar
                    bar += Int((beat / Double(last.signature.beats) - 1e-6).rounded(.up))
                    beat = 0
                }
            }
            segments.append(
                Segment(
                    start: start, length: length, bpm: point.bpm,
                    end: point.ramps && length > 0 ? next?.bpm ?? point.bpm : point.bpm,
                    signature: point.signature ?? segments.last?.signature ?? .init(4, 4), beat: beat, bar: bar))
        }
        self.segments = segments
    }

    public var isEmpty: Bool { points.isEmpty }

    private func index(at seconds: Double) -> Int { max(0, (segments.lastIndex { $0.start <= seconds + 1e-9 }) ?? 0) }

    /// The one whose tempo it is at a moment.
    public func point(at seconds: Double) -> Tempo? { isEmpty ? nil : points[index(at: seconds)] }

    public func bpm(at seconds: Double) -> Double? {
        guard !isEmpty else { return nil }
        let now = segments[index(at: seconds)]
        guard now.bpm != now.end else { return now.bpm }
        return now.bpm + (now.end - now.bpm) * min(max(0, (seconds - now.start) / now.length), 1)
    }

    public func signature(at seconds: Double) -> Tempo.Signature? {
        isEmpty ? nil : segments[index(at: seconds)].signature
    }

    /// The bar and beat a moment falls in, the first being 1 and 1.
    public func place(at seconds: Double) -> (bar: Int, beat: Int)? {
        guard !isEmpty else { return nil }
        let now = segments[index(at: seconds)]
        let beat = Int((now.beat(at: seconds) + 1e-6).rounded(.down))
        let bar = Int64(beat).floorDivided(by: Int64(now.signature.beats))
        return (now.bar + Int(bar) + 1, beat - Int(bar) * now.signature.beats + 1)
    }

    /// Where a beat of a bar is, the first being 1 and 1, or nil with no grid.
    /// Beats can have parts: 1.5 is half way to the second.
    public func seconds(bar: Int, beat: Double) -> Double? {
        guard let first = segments.first else { return nil }
        var found = first
        var place = 0.0
        for now in segments {
            let here = Double(bar - 1 - now.bar) * Double(now.signature.beats) + beat - 1
            if now.start > first.start, here < now.beat - 1e-6 { break }
            (found, place) = (now, here)
        }
        return found.seconds(at: place)
    }

    /// "12.3", or "12.3.50" half way to the next beat.
    public func text(at seconds: Double) -> String? {
        guard let place = place(at: seconds) else { return nil }
        let beat = segments[index(at: seconds)].beat(at: seconds)
        let part = Int(((beat - (beat + 1e-6).rounded(.down)) * 100).rounded())
        let after = part <= 0 ? "" : part < 10 ? ".0\(part)" : ".\(min(part, 99))"
        return "\(place.bar).\(place.beat)\(after)"
    }

    /// The moment "12.3.50" stands for, or nil if that isn't one. The beat can
    /// be left out.
    public func seconds(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        guard (1...3).contains(parts.count), numbers.count == parts.count, parts.count < 3 || parts[2].count <= 2,
            let start = seconds(bar: numbers[0], beat: 1), start >= -1e-6
        else { return nil }
        let beat = numbers.count > 1 ? numbers[1] : 1
        guard beat >= 1, beat <= signature(at: start)?.beats ?? 4 else { return nil }
        // "5" is half way, as ".5" is
        let part = numbers.count < 3 ? 0 : Double(numbers[2]) / (parts[2].count == 1 ? 10 : 100)
        return seconds(bar: numbers[0], beat: Double(beat) + part)
    }

    // MARK: Lines

    /// The closest together that lines can be with at least a time between
    /// them, all along the track.
    public func step(atLeast seconds: Double) -> Step {
        guard let shortest = segments.map({ 60 * $0.signature.quarters / max($0.bpm, $0.end) }).min(), seconds > 0
        else { return .bars(1) }
        for parts in [32, 16, 8, 4, 2, 1] where shortest / Double(parts) >= seconds { return .beats(parts) }
        let bar = segments.map { 60 * $0.signature.quarters * Double($0.signature.beats) / max($0.bpm, $0.end) }.min()!
        var bars = 1
        while bar * Double(bars) < seconds, bars < 1 << 20 { bars *= 2 }
        return .bars(bars)
    }

    /// The lines from one moment to another.
    public func lines(from: Double, to: Double, _ step: Step) -> [Line] {
        guard from <= to else { return [] }
        var lines: [Line] = []
        for (i, now) in segments.enumerated() {
            let isLast = i + 1 == segments.count
            let first = i == 0 ? from : max(from, now.start)
            let last = isLast ? to : min(to, now.start + now.length)
            guard first <= last else { continue }
            let inBar = Double(now.signature.beats)
            // the next has the line where it starts
            let end = now.beat(at: last) + (last < now.start + now.length ? 1e-6 : -0.001)
            let size: Double
            switch step {
            case .bars(let bars): size = Double(bars) * inBar
            case .beats(let parts): size = 1 / Double(parts)
            }
            // One line to four bars is bars 1, 5 and 9 all the way along, not
            // counted again from each change of time signature.
            let shift: Double =
                if case .bars(let bars) = step { Double((bars - now.bar % bars) % bars) * inBar } else { 0 }
            var count = ((now.beat(at: first) - 1e-6 - shift) / size).rounded(.up)
            while count * size + shift <= end {
                let beat = count * size + shift
                let bar = (beat / inBar + 1e-9).rounded(.down)
                lines.append(
                    Line(
                        seconds: now.seconds(at: beat), bar: now.bar + Int(bar) + 1,
                        isBar: abs(beat - bar * inBar) < 1e-6, isBeat: abs(beat - beat.rounded()) < 1e-6))
                count += 1
            }
        }
        return lines
    }

    public func nearest(to seconds: Double, _ step: Step) -> Line? {
        guard !isEmpty else { return nil }
        let now = segments[index(at: seconds)]
        let beats: Double =
            switch step {
            case .bars(let bars): Double(bars * now.signature.beats)
            case .beats(let parts): 1 / Double(parts)
            }
        let reach = beats * now.signature.quarters * 60 / min(now.bpm, now.end) * 1.01
        return lines(from: seconds - reach, to: seconds + reach, step)
            .min { abs($0.seconds - seconds) < abs($1.seconds - seconds) }
    }

    // MARK: Changing it

    /// With one of its tempos changed. Those after it either stay at the same
    /// time, or keep the beats between them and move.
    public func changing(_ new: Tempo, keepsBeats: Bool) -> TempoMap {
        guard let place = points.firstIndex(where: { $0.id == new.id }) else { return self }
        var changed = points
        changed[place] = new
        if keepsBeats {
            for i in points.indices where i > place {
                let quarters = segments[i - 1].quarters(segments[i - 1].length)
                let last = changed[i - 1]
                let speed = last.ramps ? (last.bpm + changed[i].bpm) / 2 : last.bpm
                changed[i].time = last.time + Ticks(seconds: quarters * 60 / speed)
            }
        }
        return TempoMap(changed)
    }

    /// Where a moment goes to in a changed grid, if it's to stay on its beat.
    public func carry(_ time: Ticks, to other: TempoMap) -> Ticks {
        guard !isEmpty else { return time }
        let now = index(at: time.seconds)
        guard let there = other.points.firstIndex(where: { $0.id == points[now].id }) else { return time }
        let quarters = segments[now].quarters(time.seconds - segments[now].start)
        return other.points[there].time + Ticks(seconds: other.segments[there].time(quarters))
    }

    /// How many quarter notes in a moment is, from the first tempo. With no grid
    /// they're at the usual tempo, from the start of the track.
    public func quarters(at seconds: Double) -> Double {
        guard !isEmpty else { return seconds * FadeLength.usualTempo / 60 }
        let now = index(at: seconds)
        return segments[..<now].reduce(0) { $0 + $1.quarters($1.length) }
            + segments[now].quarters(seconds - segments[now].start)
    }

    /// The moment that many quarter notes in.
    public func seconds(atQuarter quarters: Double) -> Double {
        guard !isEmpty else { return quarters * 60 / FadeLength.usualTempo }
        var left = quarters
        for now in segments.dropLast() {
            let whole = now.quarters(now.length)
            if left < whole { return now.start + now.time(left) }
            left -= whole
        }
        return segments.last!.start + segments.last!.time(left)
    }

    /// Whether something was put on a beat, or a quarter of one.
    public func isOnBeat(_ time: Ticks) -> Bool {
        nearest(to: time.seconds, .beats(4)).map { abs($0.seconds - time.seconds) < 0.002 } ?? false
    }

    /// The tempo that would put the beat at one moment at another instead.
    public func bpm(moving from: Double, to: Double) -> Double? {
        guard !isEmpty else { return nil }
        let now = segments[index(at: from)]
        guard now.bpm == now.end, from - now.start > 0.01, to - now.start > 0.01 else { return nil }
        let bpm = (now.bpm * (from - now.start) / (to - now.start) * 1000).rounded() / 1000
        return Tempo.range.contains(bpm) ? bpm : nil
    }
}

/// Works out a tempo from somebody tapping along.
public struct Taps: Equatable, Sendable {
    public private(set) var times: [Double] = []
    /// Any longer without one and they're starting again.
    public static let patience = 2.0

    public init() {}

    public mutating func tap(at seconds: Double) {
        if let last = times.last, seconds <= last || seconds - last > Self.patience { times = [] }
        times.append(seconds)
    }

    /// The straight line nearest to all the taps: the tempo, and where the
    /// first beat should have been. Nil until there are four.
    public var tempo: (bpm: Double, first: Double)? {
        guard times.count >= 4 else { return nil }
        let count = Double(times.count)
        let middle = (count - 1) / 2
        let mean = times.reduce(0, +) / count
        let spread = count * (count * count - 1) / 12
        let beat = zip(times.indices, times).reduce(0) { $0 + (Double($1.0) - middle) * ($1.1 - mean) } / spread
        guard beat > 0 else { return nil }
        let first = mean - middle * beat
        let error = zip(times.indices, times).reduce(0) { $0 + pow($1.1 - first - Double($1.0) * beat, 2) }
        let bpm = 60 / beat
        // Most music is at a whole number. If that's as likely as not, given how
        // steady the taps were, it's that.
        let doubt = (error / (count - 2) / spread).squareRoot() / beat * bpm
        let isWhole = abs(bpm - bpm.rounded()) <= max(2 * doubt, 0.05)
        let tidy = isWhole ? bpm.rounded() : (bpm * 10).rounded() / 10
        guard Tempo.range.contains(tidy) else { return nil }
        return (tidy, mean - middle * 60 / tidy)
    }
}
