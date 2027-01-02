import Accelerate

/// Hits that a stem is missing, as splitting a song can leave some in the other
/// stems: what sounds like the ones it has, and not like what's between them.
public struct MissedHits: Sendable {
    /// All there could be, in order. Like a transient's, a strength of about 0.4
    /// is likely to be right.
    public let all: [Transient]

    /// In all the stems it could be in and its own, given where its own hits are,
    /// in order.
    public init(in sound: Sound, like hits: [Double]) throws {
        let moments = try Moments(sound)
        let known = hits.map { Int(($0 * Moments.rate).rounded()) }.filter { moments.looks.indices.contains($0) }
        // fewer say too little about what they sound like
        guard known.count >= 8 else {
            all = []
            return
        }
        let looks = moments.looks(like: known)
        func near(_ place: Int) -> Range<Int> { max(0, place - 4)..<min(looks.count, place + 5) }
        // where anything starts
        let starts = looks.indices.filter { place in
            looks[place].level > 0 && !near(place).contains { looks[$0].level > looks[place].level }
        }
        let yes = known.map { near($0).max { looks[$0].level < looks[$1].level }! }

        // Between two that come as soon as they usually do, there isn't another.
        let gaps = zip(known.dropFirst(), known).map(-).sorted()
        let usual = gaps[gaps.count * 3 / 4] * 5 / 4
        var no: [Int] = []
        var next = 0
        for place in starts {
            while next < known.count, known[next] < place { next += 1 }
            guard next > 0, next < known.count, known[next] - known[next - 1] <= usual else { continue }
            if place - known[next - 1] > 8, known[next] - place > 8 { no.append(place) }
        }
        guard no.count >= 8 else {
            all = []
            return
        }
        // plenty to go by, in a long track
        let (yesses, noes) = (Self.some(of: yes), Self.some(of: no))

        let middle = yes.map { looks[$0].level }.sorted()[yes.count / 2]
        func clues(_ place: Int) -> [Double] {
            let look = looks[place]
            let level = Double(log2(max(look.level / middle, 1e-6)))
            return [
                Self.likeness(look, place, to: yesses, in: looks), Self.likeness(look, place, to: noes, in: looks),
                min(level, 0), max(level, 0),
            ]
        }
        let judge = Judge(yes: yesses.map(clues), no: noes.map(clues))
        let attacks = Attacks(sound)
        var all: [Transient] = []
        for (count, place) in starts.enumerated() {
            if count % 100 == 0 { try Task.checkCancellation() }
            let time = attacks.start(near: Double(place) / Moments.rate)
            let one = Transient(time: time, strength: pow(judge.chance(clues(place)), 4))
            if let last = all.last, time - last.time < 0.02 {
                if one.strength > last.strength { all[all.count - 1] = one }
            } else {
                all.append(one)
            }
        }
        self.all = Self.asBusy(as: hits, all)
    }

    /// A part that's missing wouldn't be busier than the rest, as a synth is that
    /// sounds something like a drum.
    private static func asBusy(as hits: [Double], _ all: [Transient]) -> [Transient] {
        let likely = all.filter { $0.strength > 0.3 }.map(\.time)
        func count(_ times: [Double], around time: Double) -> Double { Double(times.count { abs($0 - time) < 2 }) }
        let counts = hits.map { count(hits, around: $0) }.sorted()
        let most = counts[counts.count * 9 / 10] * 1.25
        return all.map { one in
            let busy = count(likely, around: one.time)
            return busy <= most
                ? one : Transient(time: one.time, strength: one.strength * pow(most / busy, 2))
        }
    }

    /// The ones to use, as for transients.
    public func all(sensitivity: Double) -> [Transient] {
        all.filter { $0.strength >= Transients.least(sensitivity) }
    }

    private static func some(of places: [Int], most: Int = 1_500) -> [Int] {
        places.count <= most ? places : (0..<most).map { places[$0 * places.count / most] }
    }

    /// How like the few nearest to it a sound is, as a drum can have several
    /// sounds. Itself doesn't count.
    private static func likeness(_ look: Look, _ place: Int, to others: [Int], in looks: [Look]) -> Double {
        var best = [Float](repeating: 0, count: 8)
        for other in others where abs(other - place) > 10 {
            let like = vDSP.dot(look.shape, looks[other].shape)
            guard like > best[0] else { continue }
            best[0] = like
            best.sort()
        }
        return Double(vDSP.mean(best))
    }
}

/// How a sound changes just after a moment, whatever its level, and by how much.
private struct Look {
    var shape: [Float]
    var level: Float
}

/// How loud a sound is in each of some bands, from moment to moment.
private struct Moments {
    static let rate = 200.0
    private static let edges: [Double] = [
        40, 80, 120, 180, 260, 360, 500, 700, 1_000, 1_400, 2_000, 2_800, 4_000, 5_600, 8_000, 11_000, 15_000,
    ]
    private static let bands = edges.count - 1
    /// How many moments are heard of a hit, and of what was there before it.
    private static let (after, before) = (13, 8)

    /// How much louder each band is for a few moments than just before.
    private(set) var looks: [Look] = []

    init(_ sound: Sound) throws {
        let spectrum = Spectrum(size: 1024)
        let width = sound.rate / Double(spectrum.size)
        let bins = Self.edges.map { min(spectrum.size / 2, Int(($0 / width).rounded())) }
        let count = Int(sound.length * Self.rate)
        var power = [[Float]](repeating: [Float](repeating: 0, count: count), count: Self.bands)
        for moment in 0..<count {
            if moment % 2_000 == 0 { try Task.checkCancellation() }
            spectrum.look(at: sound.samples, around: Int(Double(moment) * sound.rate / Self.rate))
            for band in 0..<Self.bands {
                power[band][moment] = vDSP.sumOfSquares(spectrum.loudness[bins[band]..<bins[band + 1]])
            }
        }
        looks = (0..<count).map { place in
            var shape = [Float](repeating: 0, count: Self.bands * Self.after)
            let first = place - 1
            guard first >= Self.before, first + Self.after <= count else { return Look(shape: shape, level: 0) }
            for band in 0..<Self.bands {
                let usual = vDSP.mean(power[band][first - Self.before..<first])
                for step in 0..<Self.after {
                    shape[band * Self.after + step] = max(0, power[band][first + step] - usual).squareRoot()
                }
            }
            return Look(shape: shape, level: 0)
        }
    }

    /// With each band as loud as the others in some hits, or the lows would be
    /// all that counts.
    func looks(like hits: [Int]) -> [Look] {
        let scale = (0..<Self.bands).flatMap { band -> [Float] in
            let peaks = hits.map { vDSP.maximum(looks[$0].shape[band * Self.after..<(band + 1) * Self.after]) }
            return Array(repeating: 1 / max(1e-3, peaks.sorted()[peaks.count * 3 / 4]), count: Self.after)
        }
        return looks.map { look in
            let shape = vDSP.multiply(look.shape, scale)
            let level = vDSP.sumOfSquares(shape).squareRoot()
            return level > 0 ? Look(shape: vDSP.divide(shape, level), level: level) : Look(shape: shape, level: 0)
        }
    }
}

/// Learns how much each clue says about whether something is a hit, from some
/// that are and some that aren't.
private struct Judge {
    private let middle: [Double]
    private let spread: [Double]
    private var weights: [Double]
    private var bias = 0.0

    init(yes: [[Double]], no: [[Double]]) {
        let all = yes + no
        let clues = all[0].indices
        let middle = clues.map { clue in all.reduce(0) { $0 + $1[clue] } / Double(all.count) }
        spread = clues.map { clue in
            max(1e-6, (all.reduce(0) { $0 + pow($1[clue] - middle[clue], 2) } / Double(all.count)).squareRoot())
        }
        self.middle = middle
        weights = clues.map { _ in 0 }
        for _ in 0..<400 {
            var pull = clues.map { weights[$0] * 0.002 }
            var lean = 0.0
            for (place, one) in all.enumerated() {
                // as much is made of both, however many there are of each
                let isYes = place < yes.count
                let off = (chance(one) - (isYes ? 1 : 0)) / Double(2 * (isYes ? yes.count : no.count))
                for clue in clues { pull[clue] += off * (one[clue] - middle[clue]) / spread[clue] }
                lean += off
            }
            for clue in clues { weights[clue] -= 2 * pull[clue] }
            bias -= 2 * lean
        }
    }

    func chance(_ one: [Double]) -> Double {
        var sum = bias
        for clue in one.indices { sum += weights[clue] * (one[clue] - middle[clue]) / spread[clue] }
        return 1 / (1 + exp(-sum))
    }
}
