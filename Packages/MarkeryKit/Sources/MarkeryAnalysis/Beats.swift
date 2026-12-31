import Accelerate
import MarkeryModel

/// The tempo of a track, and where its bars start.
public struct FoundTempo: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        /// On a beat, in seconds.
        public var time: Double
        public var bpm: Double
        /// Moves steadily to the next one's. The first never does.
        public var ramps = false
    }

    /// The first is the start of bar 1. More than one if it isn't steady.
    public private(set) var changes: [Change]
    /// To the bar.
    public private(set) var beats: Int
    /// How much of what starts is on the grid, against what would be by chance:
    /// 0 is no better, and 1 is all of it.
    public let fit: Double

    init(_ changes: [Change], beats: Int, fit: Double) {
        (self.changes, self.beats, self.fit) = (changes, beats, fit)
    }

    /// Twice as fast is 2, and half is 0.5.
    public func faster(by times: Double) -> FoundTempo {
        var new = self
        new.changes = changes.map { Change(time: $0.time, bpm: $0.bpm * times, ramps: $0.ramps) }
        return new.starting()
    }

    /// Bar 1 that many beats later.
    public func shifted(by count: Double) -> FoundTempo {
        var new = self
        new.changes[0].time += count * 60 / changes[0].bpm
        return new.starting()
    }

    fileprivate mutating func move(by seconds: Double) { changes[0].time += seconds }

    public func with(beats: Int) -> FoundTempo {
        var new = self
        new.beats = beats
        return new.starting()
    }

    /// With bar 1 the first whole bar there is.
    private func starting() -> FoundTempo {
        var new = self
        let bar = 60 / changes[0].bpm * Double(beats)
        // A hair before the start is the start.
        let first = (changes[0].time + 0.02) / bar
        new.changes[0].time = max(0, (first - first.rounded(.down)) * bar - 0.02)
        return new
    }

    public func tempos(_ id: (Int) -> String) -> [Tempo] {
        changes.enumerated().map { place, change in
            Tempo(
                id: id(place), time: Ticks(seconds: change.time), bpm: change.bpm, ramps: change.ramps,
                signature: place == 0 ? .init(beats, 4) : nil)
        }
    }
}

/// Finds the beat.
public struct BeatFinder {
    private let flux: Flux
    private let transients: [Transient]
    private let chroma: Chroma?
    private let length: Double

    /// `rhythm` is what to find the beat in, which can be the drums alone, and
    /// `notes` what to find where the chords change in.
    public init(rhythm: Sound, notes: Sound?) throws {
        flux = try Flux(rhythm)
        transients = Transients(rhythm, flux.all).all
        chroma = try notes.map(Chroma.init)
        length = rhythm.length
    }

    /// Nil if there isn't a beat to find.
    public func find() -> FoundTempo? {
        guard length > 4, transients.count >= 8 else { return nil }
        let pulse = pulse()
        let periods = periods(pulse)
        guard !periods.isEmpty else { return nil }
        let beats = refined(track(pulse, periods))
        guard beats.count >= 8 else { return nil }
        let changes = steady(beats, periods) ?? ramped(joined(settled(wandering(beats))), beats)
        let grid = FoundTempo(changes, beats: 4, fit: fit(changes))
        return bars(grid)
    }

    // MARK: Following the beat

    /// How much starts at each moment, evened out so that a quiet verse counts
    /// as much as a chorus, and the kick a bit more than the rest.
    private func pulse() -> [Float] { zip(even(flux.all), even(flux.low)).map { $0 + 0.5 * $1 } }

    private func even(_ flux: [Float]) -> [Float] {
        let mean = smoothed(flux, before: 50, after: 50)
        let raised = zip(flux, mean).map { max(0, $0 - $1) }
        let power = smoothed(raised.map { $0 * $0 }, before: 400, after: 400)
        let typical = vDSP.mean(power)
        return zip(raised, power).map { $0 / (max($1, 0.05 * typical) + 1e-12).squareRoot() }
    }

    private static let slowest = 45.0
    private static let fastest = 230.0
    private static let steps = 48.0

    /// How long a beat is at each moment, in moments.
    private func periods(_ pulse: [Float]) -> [Double] {
        let size = 2048
        let window = min(pulse.count, 1_000)
        let hop = 100
        let count = Int(log2(Self.fastest / Self.slowest) * Self.steps)
        let tempos = (0..<count).map { Self.slowest * pow(2, Double($0) / Self.steps) }
        // Most music is somewhere near 120.
        let usual = tempos.map { exp(-0.5 * pow(log2($0 / 120) / 0.9, 2)) }
        let shape = vDSP.window(
            ofType: Float.self, usingSequence: .hanningDenormalized, count: window, isHalfWindow: false)
        let blurred = smoothed(pulse, before: 1, after: 1)
        var scores: [[Double]] = []
        for start in stride(from: 0, through: max(0, pulse.count - window), by: hop) {
            var part = vDSP.multiply(Array(blurred[start..<start + window]), shape)
            let mean = vDSP.mean(part)
            part = zip(part, shape).map { $0 - mean * $1 * 2 }
            part += [Float](repeating: 0, count: size - part.count)
            var same = [Float](repeating: 0, count: size / 2)
            part.withUnsafeBufferPointer { part in
                for lag in 0..<size / 2 {
                    vDSP_dotpr(part.baseAddress!, 1, part.baseAddress! + lag, 1, &same[lag], vDSP_Length(size - lag))
                }
            }
            let whole = max(Double(same[0]), 1e-9)
            func at(_ lag: Double) -> Double {
                let place = Int(lag)
                guard place + 1 < same.count else { return 0 }
                let part = lag - Double(place)
                return (Double(same[place]) * (1 - part) + Double(same[place + 1]) * part) / whole
            }
            scores.append(
                tempos.indices.map { place in
                    let beat = 60 * Flux.rate / tempos[place]
                    let sum = at(beat) + 0.8 * at(2 * beat) + 0.3 * at(3 * beat) + 0.6 * at(4 * beat)
                    return max(0, sum) * usual[place]
                })
        }
        // The best way through: a tempo mostly stays, and can jump at a cost.
        let most = max(scores.joined().max() ?? 0, 1e-9)
        var best = scores[0]
        var from: [[Int]] = []
        for score in scores.dropFirst() {
            let top = best.indices.max { best[$0] < best[$1] }!
            var next = [Double](repeating: 0, count: count)
            var came = [Int](repeating: 0, count: count)
            for place in 0..<count {
                var (value, source) = (best[top] - 1.2 * most, top)
                for near in max(0, place - 4)...min(count - 1, place + 4) {
                    let there = best[near] - 0.08 * most * Double(abs(near - place))
                    if there > value { (value, source) = (there, near) }
                }
                next[place] = value + score[place]
                came[place] = source
            }
            best = next
            from.append(came)
        }
        var place = best.indices.max { best[$0] < best[$1] }!
        var path = [place]
        for came in from.reversed() {
            place = came[place]
            path.append(place)
        }
        path.reverse()
        return pulse.indices.map {
            let at = min(max(0, ($0 - window / 2 + hop / 2) / hop), path.count - 1)
            return 60 * Flux.rate / tempos[path[at]]
        }
    }

    /// The beats that are best placed on what starts, while keeping close to the
    /// tempo: Ellis, 2007.
    private func track(_ pulse: [Float], _ periods: [Double]) -> [Double] {
        let near = smoothed(pulse, before: 1, after: 1)
        var score = [Double](repeating: 0, count: near.count)
        var from = [Int](repeating: -1, count: near.count)
        for moment in near.indices {
            let period = periods[moment]
            let first = moment - Int(period * 1.6)
            let last = moment - Int(period * 0.6)
            var (best, source) = (0.0, -1)
            if last >= 0 {
                for past in max(0, first)...last {
                    let off = log(Double(moment - past) / period)
                    let value = score[past] - 200 * off * off
                    if source < 0 || value > best { (best, source) = (value, past) }
                }
                if best < 0 { (best, source) = (0, -1) }
            }
            score[moment] = Double(near[moment]) + best
            from[moment] = source
        }
        let tail = max(0, near.count - Int(periods.last! * 1.5))
        guard var moment = (tail..<near.count).max(by: { score[$0] < score[$1] }) else { return [] }
        var beats: [Double] = []
        while moment >= 0 {
            beats.append(Double(moment) / Flux.rate)
            moment = from[moment]
        }
        return beats.reversed()
    }

    /// A beat, by its number, and when it is. Some have nothing that starts on
    /// them to go by, and those are left out.
    private struct Beat {
        let number: Int
        let time: Double
        let weight: Double
    }

    private func refined(_ beats: [Double]) -> [Beat] {
        var next = 0
        return beats.enumerated().compactMap { number, beat in
            while next < transients.count, transients[next].time < beat - 0.04 { next += 1 }
            var best: Transient?
            var place = next
            while place < transients.count, transients[place].time < beat + 0.04 {
                if transients[place].strength > best?.strength ?? 0 { best = transients[place] }
                place += 1
            }
            return best.map { Beat(number: number, time: $0.time, weight: max(0.05, $0.strength)) }
        }
    }

    // MARK: Making a grid of it

    /// The line through the beats that most are close to: where number 0 is, and
    /// how long a beat is.
    private func line(_ beats: ArraySlice<Beat>) -> (start: Double, beat: Double) {
        var weights = beats.map(\.weight)
        var line = (start: 0.0, beat: 0.5)
        for round in 0..<8 {
            let sum = weights.reduce(0, +)
            guard sum > 0 else { break }
            let x = zip(beats, weights).reduce(0) { $0 + Double($1.0.number) * $1.1 } / sum
            let y = zip(beats, weights).reduce(0) { $0 + $1.0.time * $1.1 } / sum
            var (xx, xy) = (0.0, 0.0)
            for (beat, weight) in zip(beats, weights) {
                xx += weight * (Double(beat.number) - x) * (Double(beat.number) - x)
                xy += weight * (Double(beat.number) - x) * (beat.time - y)
            }
            guard xx > 0 else { break }
            line = (y - xy / xx * x, xy / xx)
            // Those that are far off count for less and less.
            let scale = max(0.004, 0.03 / Double(round + 1))
            weights = beats.map {
                let off = ($0.time - line.start - line.beat * Double($0.number)) / scale
                return $0.weight / (1 + off * off)
            }
        }
        return line
    }

    /// One tempo for all of the track, if it has one.
    private func steady(_ beats: [Beat], _ periods: [Double]) -> [FoundTempo.Change]? {
        // The one it's at for longest, then just where near that the most of
        // what starts is in time.
        let usual = Dictionary(grouping: periods) { $0 }.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }!
        let near = Flux.rate / usual.key
        func strength(_ perSecond: Double) -> Double {
            let (one, two, four) = (sum(perSecond), sum(2 * perSecond), sum(4 * perSecond))
            return one.size + two.size + four.size
        }
        // Fine enough that the ends of the track are within a sixteenth of a turn.
        let step = 1 / (64 * max(length, 10))
        let reach = Int((0.025 * near / step).rounded(.up))
        var best = (rate: near, strength: 0.0)
        for place in -reach...reach {
            let rate = near + Double(place) * step
            let there = strength(rate)
            if there > best.strength { best = (rate, there) }
        }
        var line = (start: 0.0, beat: 1 / best.rate)
        // Which part of the beat is the beat: where most of those followed are.
        let turned = sum(4 * best.rate)
        let part = line.beat / 4
        let offset = turned.phase / (2 * .pi) * part
        var votes = [Double](repeating: 0, count: 4)
        for beat in beats {
            let place = ((beat.time - offset) / part).rounded()
            votes[((Int(place) % 4) + 4) % 4] += beat.weight
        }
        // Stems are mostly cut from the start of a bar, so if that's on the grid
        // it's likely to be a beat.
        let zero = (-offset / part).rounded()
        if abs(offset + zero * part) < 0.012 { votes[((Int(zero) % 4) + 4) % 4] *= 3 }
        line.start = offset + Double(votes.indices.max { votes[$0] < votes[$1] }!) * part
        var numbered: [Beat] = []
        for _ in 0..<3 {
            numbered = transients.compactMap {
                let number = (($0.time - line.start) / line.beat).rounded()
                let off = abs($0.time - line.start - number * line.beat)
                return off < 0.035 ? Beat(number: Int(number), time: $0.time, weight: $0.strength) : nil
            }
            guard numbered.count >= 8 else { return nil }
            line = self.line(numbered[...])
        }
        guard isSteady(start: line.start, beat: line.beat) else { return nil }
        let bpm = Self.tidy(60 / line.beat, over: length, within: 0.015)
        // Turned about the middle, so the ends are out by the least.
        let middle = Double(numbered[numbered.count / 2].number)
        let start = line.start + middle * line.beat - middle * 60 / bpm
        return [.init(time: start + centre(of: numbered, start: start, beat: 60 / bpm), bpm: bpm)]
    }

    /// How much of what starts between two times does so in step with something
    /// that comes round that many times a second, and where in its turn.
    private func sum(_ perSecond: Double, from: Double = 0, to: Double = .infinity) -> (size: Double, phase: Double) {
        var (x, y, all) = (0.0, 0.0, 0.0)
        for one in transients where one.time >= from && one.time < to {
            let turn = 2 * .pi * perSecond * one.time
            x += one.strength * cos(turn)
            y += one.strength * sin(turn)
            all += one.strength
        }
        return all > 0 ? ((x * x + y * y).squareRoot() / all, atan2(y, x)) : (0, 0)
    }

    /// Whether there's nowhere that another tempo fits much better. Somewhere
    /// that none fits, like a breakdown with nothing but a pad, says nothing.
    private func isSteady(start: Double, beat: Double) -> Bool {
        let window = 10.0
        var against = 0.0
        var run = 0
        var count = 0
        for from in stride(from: 0, to: max(1, length - window / 2), by: window / 2) {
            let to = from + window
            guard transients.reduce(0, { $0 + ($1.time >= from && $1.time < to ? 1 : 0) }) >= 12 else { continue }
            count += 1
            let there = sum(4 / beat, from: from, to: to)
            let own = there.size * cos(there.phase - 2 * .pi * start * 4 / beat)
            var other = 0.0
            for place in -60...60 {
                other = max(other, sum(4 / beat * (1 + Double(place) * 0.003), from: from, to: to).size)
            }
            if other > 0.55, other - own > 0.3 {
                against += 1
                run += 1
                if run >= 3 { return false }
            } else {
                run = 0
            }
        }
        return against <= 0.15 * Double(count)
    }

    /// The tempo somebody would have typed, if it makes no difference anyone
    /// could hear.
    static func tidy(_ bpm: Double, over length: Double, within most: Double = 0.008) -> Double {
        // A whole number is likelier still.
        for (part, most) in [(1.0, most), (2, 0.008), (10, 0.008), (100, 0.008)] {
            let round = (bpm * part).rounded() / part
            // How far out it would be at either end.
            if abs(round / bpm - 1) * length / 2 < most { return round }
        }
        return (bpm * 1_000).rounded() / 1_000
    }

    /// How late the middle one is, by weight.
    private func centre(of beats: [Beat], start: Double, beat: Double) -> Double {
        let off = beats.map { ($0.time - start - Double($0.number) * beat, $0.weight) }.sorted { $0.0 < $1.0 }
        var left = off.reduce(0) { $0 + $1.1 } / 2
        for (value, weight) in off {
            left -= weight
            if left <= 0 { return value }
        }
        return 0
    }

    /// Tempo changes, no more than it takes for the grid to stay by the beats.
    private func wandering(_ beats: [Beat]) -> [FoundTempo.Change] {
        let times = evened(beats)
        func at(_ place: Int, from: Int, to: Int) -> Double {
            let part =
                Double(beats[place].number - beats[from].number) / Double(beats[to].number - beats[from].number)
            return times[from] + (times[to] - times[from]) * part
        }
        // Straight from end to end, then through whichever beat is furthest from
        // that, and so on until they're all near: Ramer, Douglas and Peucker.
        var joints = [0, beats.count - 1]
        var place = 0
        while place + 1 < joints.count {
            let (from, to) = (joints[place], joints[place + 1])
            let furthest = (from..<to).max {
                abs(times[$0] - at($0, from: from, to: to)) < abs(times[$1] - at($1, from: from, to: to))
            }!
            if to - from >= 8, abs(times[furthest] - at(furthest, from: from, to: to)) > 0.015 {
                // Not so near to another that there's hardly a tempo between.
                joints.insert(min(max(furthest, from + 4), to - 4), at: place + 1)
            } else {
                place += 1
            }
        }
        var changes: [FoundTempo.Change] = []
        var time = times[0]
        for (from, to) in zip(joints, joints.dropFirst()) {
            let count = Double(beats[to].number - beats[from].number)
            // From where the last one really left off, so nothing adds up.
            let bpm = Self.tidy(60 * count / (times[to] - time), over: times[to] - time)
            changes.append(.init(time: time, bpm: bpm))
            time += count * 60 / bpm
        }
        return changes
    }

    /// Without tempos at the start and end that aren't really there: with little
    /// to go by, the beat can be followed wrongly until the drums come in.
    private func settled(_ changes: [FoundTempo.Change]) -> [FoundTempo.Change] {
        /// How much of what's between two times is on the quarter beats.
        func fit(_ change: FoundTempo.Change, _ from: Double, _ to: Double) -> Double {
            let there = sum(change.bpm / 15, from: from, to: to)
            return there.size * cos(there.phase - 2 * .pi * change.time * change.bpm / 15)
        }
        /// How much better its own tempo has to be: more, the less there is.
        func doubt(_ from: Double, _ to: Double) -> Double {
            0.1 + 3 / Double(transients.reduce(1) { $0 + ($1.time >= from && $1.time < to ? 1 : 0) })
        }
        var changes = changes
        while changes.count > 1 {
            let (first, second) = (changes[0], changes[1])
            guard fit(second, 0, second.time) > fit(first, 0, second.time) - doubt(0, second.time) else { break }
            changes.removeFirst()
        }
        while changes.count > 1 {
            let (last, before) = (changes[changes.count - 1], changes[changes.count - 2])
            let own = fit(last, last.time, .infinity)
            guard fit(before, last.time, .infinity) > own - doubt(last.time, .infinity) else { break }
            changes.removeLast()
        }
        // Half a beat lost or gained part way through looks like another tempo
        // for a moment, and then the same grid again.
        var place = 1
        while place + 1 < changes.count {
            let (before, slip, after) = (changes[place - 1], changes[place], changes[place + 1])
            let end = place + 2 < changes.count ? changes[place + 2].time : Double.infinity
            let own = (fit(slip, slip.time, after.time) + fit(after, after.time, end)) / 2
            let with = (fit(before, slip.time, after.time) + fit(before, after.time, end)) / 2
            if abs(after.bpm / before.bpm - 1) < 0.002, with > own - doubt(slip.time, end) {
                changes.removeSubrange(place...place + 1)
            } else {
                place += 1
            }
        }
        return changes
    }

    /// With the first where most of what's in it says, and each of the rest from
    /// where the one before it really ends.
    private func joined(_ changes: [FoundTempo.Change]) -> [FoundTempo.Change] {
        var changes = changes
        let part = 15 / changes[0].bpm
        let end = changes.count > 1 ? changes[1].time : .infinity
        let near = transients.compactMap { one -> Beat? in
            let number = ((one.time - changes[0].time) / part).rounded()
            let off = abs(one.time - changes[0].time - number * part)
            return one.time < end && off < 0.03 ? Beat(number: Int(number), time: one.time, weight: one.strength) : nil
        }
        let counts = zip(changes, changes.dropFirst()).map { (($1.time - $0.time) * $0.bpm / 60).rounded() }
        let ends = changes.dropFirst().map(\.time)
        changes[0].time += centre(of: near, start: changes[0].time, beat: part)
        for (place, count) in counts.enumerated() {
            let length = ends[place] - changes[place].time
            changes[place].bpm = Self.tidy(60 * count / length, over: length)
            changes[place + 1].time = changes[place].time + count * 60 / changes[place].bpm
        }
        return changes
    }

    /// With one ramp in place of steps that go the same way, where the beats are
    /// as close to it. Only between two tempos: one that's still changing as the
    /// track starts or ends stays as steps.
    private func ramped(_ changes: [FoundTempo.Change], _ beats: [Beat]) -> [FoundTempo.Change] {
        var changes = changes
        var from = 0
        while from + 2 < changes.count {
            let isFaster = changes[from + 1].bpm > changes[from].bpm
            var last = from + 1
            while last + 1 < changes.count, (changes[last + 1].bpm > changes[last].bpm) == isFaster { last += 1 }
            while last >= from + 2 {
                if let new = ramp(changes, from, last, beats) {
                    changes = new
                    from += 1
                    break
                }
                last -= 1
            }
            from += 1
        }
        return changes
    }

    private func ramp(_ changes: [FoundTempo.Change], _ from: Int, _ to: Int, _ beats: [Beat]) -> [FoundTempo.Change]? {
        let (before, after) = (changes[from], changes[to])
        let end = to + 1 < changes.count ? changes[to + 1].time : length
        let near = beats.filter { $0.time >= before.time && $0.time < end }
        /// How far a beat is from the nearest there should be, at most 30 ms.
        func off(_ place: Double, _ bpm: Double) -> Double { min(0.03, abs(place - place.rounded()) * 60 / bpm) }
        func mean(_ off: (Double) -> Double) -> Double {
            near.reduce(0) { $0 + off($1.time) } / Double(max(1, near.count))
        }
        let steps = mean { time in
            let change = changes.last { $0.time <= time } ?? before
            return off((time - change.time) * change.bpm / 60, change.bpm)
        }
        let counts = (from..<to).map { ((changes[$0 + 1].time - changes[$0].time) * changes[$0].bpm / 60).rounded() }
        let (first, all) = (counts[0], counts.reduce(0, +))
        // The steps start and end a little way into it.
        let reach = 24.0
        var best: (off: Double, start: Double, end: Double, last: Double)?
        for start in stride(from: max(4, first - reach), through: first + reach, by: 1) {
            let begins = before.time + start * 60 / before.bpm
            for last in stride(from: max(start + 8, all - reach), through: all + reach, by: 1) {
                let lasts = 120 * (last - start) / (before.bpm + after.bpm)
                let ends = begins + lasts
                // What comes after has to stay where it was found.
                let moved = ends - after.time - (last - all) * 60 / after.bpm
                guard ends < end, abs(moved) < 0.02 else { continue }
                let there = mean { time in
                    if time < begins { return off((time - before.time) * before.bpm / 60, before.bpm) }
                    if time >= ends { return off((time - ends) * after.bpm / 60, after.bpm) }
                    let past = time - begins
                    let speed = (after.bpm - before.bpm) / lasts
                    return off((before.bpm + speed * past / 2) * past / 60, before.bpm + speed * past)
                }
                if there < best?.off ?? .infinity { best = (there, begins, ends, moved) }
            }
        }
        guard let best, best.off < steps + 0.001 else { return nil }
        var new = Array(changes[...from])
        new.append(.init(time: best.start, bpm: before.bpm, ramps: true))
        new.append(.init(time: best.end, bpm: after.bpm))
        return new + changes[(to + 1)...].map { .init(time: $0.time + best.last, bpm: $0.bpm, ramps: $0.ramps) }
    }

    /// When each beat would be if it were played tightly: on the line through
    /// those either side or, where the tempo changes, those before or after,
    /// whichever they're closest to.
    private func evened(_ beats: [Beat]) -> [Double] {
        beats.indices.map { place in
            var best = (off: Double.infinity, time: beats[place].time)
            for from in [place - 6, place - 3, place] {
                let part = max(0, from)..<min(beats.count, from + 7)
                guard part.count == 7 else { continue }
                let line = line(beats[part])
                let off = part.reduce(0) {
                    $0 + min(0.03, abs(beats[$1].time - line.start - line.beat * Double(beats[$1].number)))
                }
                if off < best.off { best = (off, line.start + line.beat * Double(beats[place].number)) }
            }
            return best.time
        }
    }

    /// How much is on the grid's quarter beats.
    private func fit(_ changes: [FoundTempo.Change]) -> Double {
        var (on, all, chance) = (0.0, 0.0, 0.0)
        let map = TempoMap(FoundTempo(changes, beats: 4, fit: 0).tempos { "\($0)" })
        for one in transients where one.strength > 0.2 {
            let part = 15 / (map.bpm(at: one.time) ?? changes[0].bpm)
            if let line = map.nearest(to: one.time, .beats(4)), abs(line.seconds - one.time) < 0.015 {
                on += one.strength
            }
            chance += one.strength * min(1, 0.03 / part)
            all += one.strength
        }
        return all > chance ? min(max(0, (on - chance) / (all - chance)), 1) : 0
    }

    // MARK: The bars

    /// How many beats there are to a bar, and which is the first: chords change
    /// and the kick lands on it, and the snare doesn't.
    private func bars(_ grid: FoundTempo) -> FoundTempo {
        var grid = grid
        var map = TempoMap(grid.tempos { "\($0)" })
        var times = map.lines(from: 0, to: length, .beats(1)).filter(\.isBeat).map(\.seconds)
        guard times.count >= 12 else { return grid }
        func most(_ values: [Float], _ time: Double) -> Double {
            let middle = Int((time * Flux.rate).rounded())
            guard middle >= 0, middle < values.count else { return 0 }
            return Double(values[max(0, middle - 3)...min(values.count - 1, middle + 3)].max()!)
        }
        // Hats between the beats can be taken for them, but not with the kick.
        let half = (times[1] - times[0]) / 2
        func kick(_ off: Double) -> Double { times.reduce(0) { $0 + most(flux.low, $1 + off) } }
        let isFromStart = abs(times[0] / (2 * half) - (times[0] / (2 * half)).rounded()) * 2 * half < 0.012
        if !isFromStart, kick(half) > 1.5 * kick(0) {
            grid.move(by: times[0] > half ? -half : half)
            map = TempoMap(grid.tempos { "\($0)" })
            times = map.lines(from: 0, to: length, .beats(1)).filter(\.isBeat).map(\.seconds)
        }
        func even(_ values: [Double]) -> [Double] {
            let mean = values.reduce(0, +) / Double(values.count)
            let spread = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
            return values.map { spread > 0 ? ($0 - mean) / spread : 0 }
        }
        let kicks = even(times.map { most(flux.low, $0) })
        let snares = even(times.map { most(flux.high, $0) })
        var moves = [Double](repeating: 0, count: times.count)
        if let chroma {
            for place in 1..<times.count - 1 {
                let before = chroma.average(from: times[place - 1] + 0.05, to: times[place] - 0.05).map(Double.init)
                let after = chroma.average(from: times[place] + 0.05, to: times[place + 1] - 0.05).map(Double.init)
                let isSound = before.contains { $0 > 0 } && after.contains { $0 > 0 }
                moves[place] = isSound ? 1 - likeness(before, after) : 0
            }
        }
        let score = zip(even(moves), zip(kicks, snares)).map { 1.5 * $0 + $1.0 - 0.6 * $1.1 }
        func best(of beats: Int) -> (first: Int, lead: Double) {
            var sums = (0..<beats).map { first in
                let own = stride(from: first, to: score.count, by: beats).map { score[$0] }
                return own.reduce(0, +) / Double(own.count)
            }
            // As above: the start is likely to be the start of a bar.
            let beat = times[1] - times[0]
            let zero = (times[0] / beat).rounded()
            if abs(times[0] - zero * beat) < 0.012 { sums[(beats - Int(zero) % beats) % beats] += 1 }
            let first = sums.indices.max { sums[$0] < sums[$1] }!
            return (first, sums[first])
        }
        /// How like itself the track is, that many beats on.
        func like(_ beats: Int) -> Double {
            guard score.count > beats + 4 else { return 0 }
            return [kicks, snares, score].reduce(0) {
                $0 + likeness(Array($1.dropLast(beats)), Array($1.dropFirst(beats)))
            }
        }
        let three = (like(3) + like(6)) / 2
        let four = (like(4) + like(8)) / 2
        // Nearly all of it's in four, so three has to be plain to hear.
        let beats = three > four + 0.45 ? 3 : 4
        let first = best(of: beats).first
        let new = FoundTempo(
            [.init(time: times[first], bpm: map.bpm(at: times[first]) ?? grid.changes[0].bpm)]
                + grid.changes.dropFirst().filter { $0.time > times[first] + 0.01 }, beats: beats, fit: grid.fit)
        return new.shifted(by: 0)
    }
}
