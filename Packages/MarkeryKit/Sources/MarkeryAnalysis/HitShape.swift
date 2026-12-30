import Accelerate

/// How a hit comes up, holds and dies away, in seconds.
public struct HitShape: Equatable, Sendable {
    public var rise: Double
    public var hold: Double
    public var fall: Double

    public init(rise: Double, hold: Double, fall: Double) { (self.rise, self.hold, self.fall) = (rise, hold, fall) }

    /// The middle one of each, for a lane of hits that are much the same.
    public static func middle(of shapes: [HitShape]) -> HitShape? {
        guard !shapes.isEmpty else { return nil }
        let middle = { (part: KeyPath<HitShape, Double>) in shapes.map { $0[keyPath: part] }.sorted()[shapes.count / 2]
        }
        return HitShape(rise: middle(\.rise), hold: middle(\.hold), fall: middle(\.fall))
    }
}

/// How loud a sound is all the way through, to say how each hit in it goes.
struct Loudness: Sendable {
    /// About 200, but a whole number of samples each.
    private let perSecond: Double
    /// How many moments either side each one hears.
    private static let reach = 2
    private let levels: [Float]

    init(_ sound: Sound, _ part: Transients.Part) {
        let size = max(1, Int(sound.rate / 200))
        perSecond = sound.rate / Double(size)
        guard sound.samples.count >= size else {
            levels = []
            return
        }
        var peaks = [Float](repeating: 0, count: sound.samples.count / size)
        sound.samples.withUnsafeBufferPointer { samples in
            if part == .all {
                for place in peaks.indices {
                    vDSP_maxmgv(samples.baseAddress! + place * size, 1, &peaks[place], vDSP_Length(size))
                }
            } else {
                // only what's below about 150 Hz
                let amount = Float(1 - exp(-2 * .pi * 150 / sound.rate))
                var (once, twice): (Float, Float) = (0, 0)
                for place in 0..<peaks.count * size {
                    once += amount * (samples[place] - once)
                    twice += amount * (once - twice)
                    peaks[place / size] = max(peaks[place / size], abs(twice))
                }
            }
        }
        // long enough that a low note's own wave doesn't look like it stopping
        levels = peaks.indices.map { peaks[max(0, $0 - Self.reach)...min(peaks.count - 1, $0 + Self.reach)].max()! }
    }

    /// Of a hit, up to where the next one starts.
    func shape(from start: Double, to next: Double) -> HitShape {
        let from = max(0, Int((start * perSecond).rounded()))
        // short of the next, which can be heard a little before it starts
        let to = min(levels.count, next.isFinite ? Int(next * perSecond) - 3 : levels.count)
        guard to > from + 1, let peak = levels[from..<to].max(), peak > 0 else {
            return HitShape(rise: 0, hold: 0, fall: 0)
        }
        let up = levels[from..<to].firstIndex { $0 >= 0.85 * peak }!
        // sooner than a frame or so can't be seen
        let rise = Double(up - from) / perSecond
        let shown = rise < 0.03 ? 0 : rise
        // one that's still going at the next holds until then
        let quietest = levels[up..<to].min()!
        if quietest > 0.5 * peak { return HitShape(rise: shown, hold: Double(to - up) / perSecond, fall: 0) }
        // each is heard that much late, as it's the loudest of what's near
        let gone = levels[up..<to].firstIndex { $0 < 0.1 * peak }.map { max(up, $0 - Self.reach) } ?? to
        let loud = levels[up..<max(up + 1, gone)].lastIndex { $0 >= 0.7 * peak }.map { max(up, $0 - Self.reach) } ?? up
        let hold = Double(loud - up) / perSecond
        let fall = Double(max(0, gone - loud)) / perSecond
        // a drum starts to die away at once
        return hold < 0.3 * fall
            ? HitShape(rise: shown, hold: 0, fall: hold + fall) : HitShape(rise: shown, hold: hold, fall: fall)
    }
}
