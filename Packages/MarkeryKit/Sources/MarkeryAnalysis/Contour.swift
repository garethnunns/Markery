import Accelerate
import MarkeryModel

/// How loud a stem is and how high its notes are, all the way through: what a
/// curve that follows it is made from.
public struct Contour: Sendable {
    /// Moments a second.
    public static let rate = 100.0
    /// From 0, for silence, to 1 for about as loud as it gets.
    public private(set) var level: [Float] = []
    /// As a MIDI note, with parts of one. It's held through what has no note of
    /// its own, and nil only before the first.
    public private(set) var pitch: [Float?] = []

    public init(_ sound: Sound) throws {
        level = Self.level(of: sound)
        let found = try Self.pitch(of: sound.quartered, count: level.count)
        var last = found.first { $0 != nil } ?? nil
        pitch = found.map { note in
            if let note { last = note }
            return last
        }
    }

    // MARK: Level

    /// How far below its loudest counts as silence, in decibels.
    private static let depth: Float = 34

    private static func level(of sound: Sound) -> [Float] {
        let hop = sound.rate / rate
        let count = Int(sound.length * rate)
        guard count > 0 else { return [] }
        let reach = Int(hop * 1.5)
        var loud = [Float](repeating: 0, count: count)
        sound.samples.withUnsafeBufferPointer { samples in
            for moment in 0..<count {
                let middle = Int((Double(moment) + 0.5) * hop)
                let (from, to) = (max(0, middle - reach), min(samples.count, middle + reach))
                vDSP_rmsqv(samples.baseAddress! + from, 1, &loud[moment], vDSP_Length(to - from))
            }
        }
        // one loud bang doesn't make the rest quiet
        let top = max(loud.sorted()[Int(Double(count - 1) * 0.98)], 1e-5)
        // curved, or all but silence is near the top
        return loud.map { powf(min(1, max(0, 1 + 20 * log10f(max($0, 1e-9) / top) / depth)), 1.4) }
    }

    // MARK: Pitch

    /// The lowest it listens for, E1 less a little, and how many steps there
    /// are to a semitone.
    private static let lowest = 27.0
    private static let steps = 4
    private static let notes = 70

    /// Each moment's note, or nil where there isn't one. The note is the one
    /// whose harmonics there are most of, less what's halfway between them
    /// (which is what tells a note from the one an octave down: Camacho, 2007),
    /// and the way through them all is the one that jumps about least.
    private static func pitch(of sound: Sound, count: Int) throws -> [Float?] {
        let spectrum = Spectrum(size: 2048)
        let width = sound.rate / Double(spectrum.size)
        let top = Double(spectrum.size / 2 - 2)
        let places = notes * steps
        // where in the spectrum to look for each note, and how much each counts
        var bins: [Int32] = []
        var parts: [Float] = []
        var weights: [Float] = []
        var ranges: [Range<Int>] = []
        for place in 0..<places {
            let frequency = 440 * pow(2, (lowest + Double(place) / Double(steps) - 69) / 12) / width
            let start = bins.count
            var sum: Float = 0
            for harmonic in 1...8 where Double(harmonic) * frequency < top {
                let weight = 1 / Float(harmonic).squareRoot()
                sum += weight
                let there = [(0.0, weight), (-0.5, -weight / 2), (0.5, -weight / 2)]
                for (off, weight) in there {
                    let bin = (Double(harmonic) + off) * frequency
                    guard bin < top else { continue }
                    bins.append(Int32(bin))
                    parts.append(Float(bin - bin.rounded(.down)))
                    weights.append(weight)
                }
            }
            for index in start..<weights.count { weights[index] /= sum.squareRoot() }
            ranges.append(start..<bins.count)
        }

        // the best way to each note, and where each came from
        let jump: Float = 0.35
        let slide: Float = 0.03
        var best = [Float](repeating: 0, count: places)
        var next = best
        var strength = best
        var from = [Int16](repeating: 0, count: places * count)
        var clear = [Float](repeating: 0, count: places * count)
        let hop = sound.rate / rate
        for moment in 0..<count {
            if moment % 500 == 0 { try Task.checkCancellation() }
            spectrum.look(at: sound.samples, around: Int((Double(moment) + 0.5) * hop))
            var bright = vForce.sqrt(spectrum.loudness)
            let size = vDSP.rootMeanSquare(bright) * Float(bright.count).squareRoot()
            if size > 1e-4 { bright = vDSP.divide(bright, size) } else { vDSP.fill(&bright, with: 0) }
            bright.withUnsafeBufferPointer { bright in
                for place in 0..<places {
                    var sum: Float = 0
                    for index in ranges[place] {
                        let bin = Int(bins[index])
                        sum += weights[index] * (bright[bin] + parts[index] * (bright[bin + 1] - bright[bin]))
                    }
                    strength[place] = max(0, sum)
                }
            }
            let anywhere = best.indices.max { best[$0] < best[$1] }!
            for place in 0..<places {
                var (most, came) = (best[anywhere] - jump, anywhere)
                for near in max(0, place - 2)...min(places - 1, place + 2) {
                    let score = best[near] - slide * Float(abs(near - place))
                    if score > most { (most, came) = (score, near) }
                }
                next[place] = most + strength[place]
                from[moment * places + place] = Int16(came)
                clear[moment * places + place] = strength[place]
            }
            let least = next.min()!
            for place in 0..<places { best[place] = next[place] - least }
        }
        guard count > 0 else { return [] }
        var found = [Float?](repeating: nil, count: count)
        var place = best.indices.max { best[$0] < best[$1] }!
        for moment in (0..<count).reversed() {
            let at = moment * places
            if clear[at + place] > 0.25 {
                // between the steps, from how clear those either side are
                var off: Float = 0
                if place > 0, place < places - 1 {
                    let (a, b, c) = (clear[at + place - 1], clear[at + place], clear[at + place + 1])
                    if a - 2 * b + c < 0 { off = min(0.5, max(-0.5, 0.5 * (a - c) / (a - 2 * b + c))) }
                }
                found[moment] = Float(lowest) + (Float(place) + off) / Float(steps)
            }
            place = Int(from[at + place])
        }
        return found
    }
}

// MARK: As a curve

extension Contour {
    /// A curve that follows it. `mix` is 0 for only how loud it is, 1 for only
    /// how high, and between them some of each. `detail`, from 0 to 1, is how
    /// closely it follows.
    public func curve(mix: Double, detail: Double) -> Curve {
        guard level.count > 2 else { return Curve() }
        let wanted = values(mix: Float(mix), detail: detail)
        // a point each at the start and end, then wherever it's furthest out
        let least = 0.02 + 0.06 * pow(1 - detail, 2)
        var slopes = [Float](repeating: 0, count: wanted.count)
        for at in wanted.indices {
            let (a, b) = (max(0, at - 2), min(wanted.count - 1, at + 2))
            slopes[at] = (wanted[b] - wanted[a]) / Float(b - a)
        }
        var places = [0]
        func add(_ from: Int, _ to: Int) {
            let long = Float(to - from)
            var (worst, off) = (0, Float(0))
            if to - from > 2 {
                for at in from + 1..<to {
                    let u = Float(at - from) / long
                    let v = 1 - u
                    let (a, d) = (wanted[from], wanted[to])
                    let b = min(1, max(0, a + slopes[from] * long / 3))
                    let c = min(1, max(0, d - slopes[to] * long / 3))
                    let there = v * v * v * a + 3 * v * v * u * b + 3 * v * u * u * c + u * u * u * d
                    if abs(there - wanted[at]) > off { (worst, off) = (at, abs(there - wanted[at])) }
                }
            }
            // no closer together than anybody could see
            if off > Float(least), to - from > 6 {
                let split = min(to - 3, max(from + 3, worst))
                add(from, split)
                add(split, to)
            } else {
                places.append(to)
            }
        }
        // Nothing is nothing: what follows it, such as a light, would be left on
        // by the least bit more. So it's there for all of a silence.
        var silences: [ClosedRange<Int>] = []
        for at in wanted.indices where wanted[at] == 0 {
            slopes[at] = 0
            if let last = silences.last, last.upperBound == at - 1 {
                silences[silences.count - 1] = last.lowerBound...at
            } else {
                silences.append(at...at)
            }
        }
        // in lengths, so that a long one isn't looked through from end to end each time
        func follow(to end: Int) {
            while places.last! < end {
                let from = places.last!
                add(from, end - from < 1_500 ? end : from + 1_000)
            }
        }
        for silence in silences where silence.count > 10 {
            follow(to: silence.lowerBound)
            if places.last! < silence.upperBound { places.append(silence.upperBound) }
        }
        follow(to: wanted.count - 1)
        // nor any along the middle of a flat stretch, such as a silence
        var kept = [0]
        for (index, place) in places.enumerated().dropFirst() {
            if index < places.count - 1 {
                let around = wanted[kept.last!...places[index + 1]]
                if around.allSatisfy({ abs($0 - wanted[place]) < 0.002 }) { continue }
            }
            kept.append(place)
        }
        places = kept
        let points = places.enumerated().map { index, place -> CurvePoint in
            func handle(_ other: Int) -> CurveHandle? {
                guard places.indices.contains(other) else { return nil }
                let long = Float(places[other] - place) / 3
                let end = min(1, max(0, wanted[place] + slopes[place] * long))
                return CurveHandle(time: Self.time(long), value: Self.tidy(end - wanted[place]))
            }
            return CurvePoint(
                time: Self.time(Float(place)), value: Self.tidy(wanted[place]), handleIn: handle(index - 1),
                handleOut: handle(index + 1))
        }
        return Curve(points)
    }

    private static func time(_ moments: Float) -> Ticks {
        Ticks(seconds: (Double(moments) / rate * 1_000).rounded() / 1_000)
    }
    /// To a thousandth, as nobody could see any closer.
    private static func tidy(_ value: Float) -> Double { (Double(value) * 1_000).rounded() / 1_000 }

    /// What it's to follow, at each moment, from 0 to 1.
    func values(mix: Float, detail: Double) -> [Float] {
        let heard = level.indices.filter { level[$0] > 0.2 && pitch[$0] != nil }.map { pitch[$0]! }.sorted()
        var height = [Float](repeating: 0, count: level.count)
        if let first = heard.first {
            // its own range, or half an octave if it hardly moves
            var (low, high) = (heard[heard.count / 50], heard[heard.count - 1 - heard.count / 50])
            if first.isFinite, high - low < 6 { (low, high) = ((low + high) / 2 - 3, (low + high) / 2 + 3) }
            for at in level.indices {
                // the lowest is still up a little, so it isn't taken for silence
                height[at] = pitch[at].map { 0.15 + 0.85 * min(1, max(0, ($0 - low) / (high - low))) } ?? 0
            }
        }
        // in a gap between notes it stays up, and in silence it comes down
        let reach = Int(Self.rate * 0.25)
        var there = [Float](repeating: 0, count: level.count)
        var last = -reach - 1
        for at in level.indices {
            if level[at] > 0.04 { last = at }
            if at - last <= reach { there[at] = 1 }
        }
        let reached = Int((Self.rate * (0.3 * pow(1 - detail, 1.5) + 0.03)).rounded())
        var mixed = level.indices.map { (1 - mix) * level[$0] + mix * height[$0] * there[$0] }
        for _ in 0..<2 { mixed = smoothed(mixed, before: reached, after: reached) }
        // what's left of the other stems in a gap isn't this one playing
        return mixed.map { min(1, max(0, ($0 - 0.03) / 0.97)) }
    }
}
