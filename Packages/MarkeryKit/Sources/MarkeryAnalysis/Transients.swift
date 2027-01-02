import Accelerate

/// Where a sound starts.
public struct Transient: Equatable, Sendable {
    /// In seconds.
    public var time: Double
    /// Against the strongest in the same sound, from 0 to 1, by how much the
    /// sound changes or how far its level jumps, whichever is more.
    public var strength: Double
}

/// Where sounds start in a stem, or in a whole track.
public struct Transients: Sendable {
    /// What to listen to. The kick is nearly all there is in the lows, so they
    /// find it in a whole kit.
    public enum Part: Sendable { case all, low }

    /// All there could be, however faint, in order.
    public let all: [Transient]
    private let loudness: Loudness?

    public init(_ sound: Sound, _ part: Part = .all) throws {
        let flux = try Flux(sound)
        self.init(sound, part == .all ? flux.all : flux.low, Loudness(sound, part))
    }

    init(_ sound: Sound, _ flux: [Float], _ loudness: Loudness? = nil) {
        self.loudness = loudness
        let usual = smoothed(flux, before: 10, after: 6)
        var found: [(moment: Int, strength: Float)] = []
        for moment in flux.indices {
            let value = flux[moment]
            let near = max(0, moment - 3)...min(flux.count - 1, moment + 3)
            guard value - usual[moment] > 0.02, value == flux[near].max(), found.last?.moment ?? -9 < moment - 3 else {
                continue
            }
            found.append((moment, value - usual[moment]))
        }
        // The few strongest can be much stronger than the rest.
        let strengths = found.map(\.strength).sorted()
        let full = strengths.isEmpty ? 1 : strengths[Int(Double(strengths.count - 1) * 0.95)]
        let attacks = Attacks(sound)
        var all: [Transient] = []
        for (moment, strength) in found {
            let time = attacks.start(near: Double(moment) / Flux.rate)
            // Two that turn out to be the same one.
            if let last = all.last, time - last.time < 0.02 {
                all[all.count - 1].strength = max(last.strength, Double(min(1, strength / full)))
                continue
            }
            all.append(Transient(time: time, strength: Double(min(1, strength / full))))
        }
        // With a whole band playing, a drum changes the sound less, but its level
        // still jumps. What's far quieter than the rest is usually something
        // else, heard faintly in a stem that's been split.
        func most(_ values: [Float]) -> Float {
            values.isEmpty ? 0 : values.sorted()[Int(Double(values.count - 1) * 0.95)]
        }
        let (levels, jumps) = (all.map { attacks.level(from: $0.time) }, all.map { attacks.jump(at: $0.time) })
        let (faint, jump) = (most(levels) * 0.063, most(jumps))  // 24 dB below
        for place in all.indices {
            if levels[place] < faint { all[place].strength *= Double(levels[place] / faint).squareRoot() }
            if jump > 0 { all[place].strength = max(all[place].strength, Double(min(1, jumps[place] / jump))) }
        }
        self.all = all
    }

    /// How each of some hits comes up and dies away, given where they start, in
    /// order. One is over by the time the next starts.
    public func shapes(of times: [Double]) -> [HitShape] {
        guard let loudness else { return [] }
        return times.indices.map { place in
            loudness.shape(from: times[place], to: place + 1 < times.count ? times[place + 1] : .infinity)
        }
    }

    static func least(_ sensitivity: Double) -> Double { pow(1 - min(max(sensitivity, 0), 1), 2) }

    /// The ones to use. `sensitivity` is from 0, for only the strongest, to 1
    /// for all of them, and of those closer together than `gap` the strongest is
    /// kept.
    public func chosen(sensitivity: Double, gap: Double) -> [Transient] {
        let least = Self.least(sensitivity)
        var kept: [Transient] = []
        for one in all where one.strength >= least {
            if let last = kept.last, one.time - last.time < gap {
                if one.strength > last.strength { kept[kept.count - 1] = one }
            } else {
                kept.append(one)
            }
        }
        return kept
    }
}

/// How loud a sound is from moment to moment, to find just where one starts.
struct Attacks {
    private static let samples = 32
    private let loudness: [Float]
    private let perSecond: Double

    init(_ sound: Sound) {
        perSecond = sound.rate / Double(Self.samples)
        let count = sound.samples.count / Self.samples
        var loudness = [Float](repeating: 0, count: count)
        sound.samples.withUnsafeBufferPointer { samples in
            for place in 0..<count {
                vDSP_maxmgv(
                    samples.baseAddress! + place * Self.samples, 1, &loudness[place], vDSP_Length(Self.samples))
            }
        }
        self.loudness = loudness
    }

    /// The loudest it is just after then.
    func level(from time: Double) -> Float {
        let from = min(max(0, Int(time * perSecond)), loudness.count)
        return loudness[from..<min(from + Int(0.06 * perSecond), loudness.count)].max() ?? 0
    }

    /// How far it goes up from just before then.
    func jump(at time: Double) -> Float {
        let place = min(max(0, Int(time * perSecond)), loudness.count)
        let before = loudness[max(0, place - Int(0.02 * perSecond))..<place].max() ?? 0
        return max(0, level(from: time) - before)
    }

    /// The steepest rise near there, followed back to where it began.
    func start(near time: Double) -> Double {
        let middle = Int(time * perSecond)
        let reach = Int(0.006 * perSecond)
        let from = max(reach, middle - Int(0.025 * perSecond))
        let to = min(loudness.count - reach, middle + Int(0.035 * perSecond))
        guard from < to else { return max(0, time) }
        var best = (place: middle, rise: Float(0), floor: Float(0), peak: Float(0))
        for place in from..<to {
            // Long enough that a low note's own wave isn't a rise.
            let floor = loudness[max(0, place - 3 * reach)..<place].max()!
            let peak = loudness[place..<place + reach].max()!
            if peak - floor > best.rise { best = (place, peak - floor, floor, peak) }
        }
        guard best.rise > 0 else { return max(0, time) }
        let edge = best.floor + 0.1 * best.rise
        var place = best.place
        while place < min(best.place + reach, loudness.count - 1), loudness[place] < edge { place += 1 }
        return Double(place) / perSecond
    }
}
