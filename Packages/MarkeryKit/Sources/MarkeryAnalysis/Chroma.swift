import Accelerate
import MarkeryModel

/// How much there is of each of the twelve notes, from moment to moment.
struct Chroma {
    static let hop = 512
    /// Moments a second.
    let rate: Double
    /// From C, each adding up to 1, or nothing in silence.
    var notes: [[Float]] = []
    /// Of the bass alone, for the whole track.
    var bass = [Float](repeating: 0, count: 12)

    init(_ sound: Sound) throws {
        let sound = sound.quartered
        rate = sound.rate / Double(Self.hop)
        let spectrum = Spectrum(size: 4096)
        let width = sound.rate / Double(spectrum.size)
        let bins = Int(60 / width)..<min(Int(2_000 / width), spectrum.size / 2 - 1)
        var peaks: [(note: Double, loudness: Float, moment: Int)] = []
        let count = sound.samples.count / Self.hop
        for moment in 0..<count {
            if moment % 200 == 0 { try Task.checkCancellation() }
            spectrum.look(at: sound.samples, around: moment * Self.hop)
            let there = spectrum.loudness
            let least = (there[bins].max() ?? 0) * 0.03
            guard least > 1e-6 else { continue }
            for bin in bins where there[bin] > least && there[bin] > there[bin - 1] && there[bin] >= there[bin + 1] {
                // Between the bins, from how loud those either side are.
                let (a, b, c) = (log(there[bin - 1] + 1e-9), log(there[bin]), log(there[bin + 1] + 1e-9))
                let bend = a - 2 * b + c
                let place = Double(bin) + (bend < 0 ? Double(0.5 * (a - c) / bend) : 0)
                peaks.append((69 + 12 * log2(place * width / 440), there[bin].squareRoot(), moment))
            }
        }
        // Not all music is tuned to 440 Hz.
        var (x, y) = (0.0, 0.0)
        for peak in peaks {
            x += Double(peak.loudness) * cos(2 * .pi * peak.note)
            y += Double(peak.loudness) * sin(2 * .pi * peak.note)
        }
        let tuning = atan2(y, x) / (2 * .pi)
        notes = [[Float]](repeating: [Float](repeating: 0, count: 12), count: count)
        for peak in peaks {
            let nearest = (peak.note - tuning).rounded()
            // One that's between two notes isn't much of either.
            let far = abs(peak.note - tuning - nearest)
            let weight = peak.loudness * Float(max(0, 1 - 2 * far))
            let note = Int(nearest) % 12
            notes[peak.moment][note] += weight
            if nearest < 50 { bass[note] += weight }
        }
        for moment in notes.indices {
            let sum = vDSP.sum(notes[moment])
            if sum > 0 { notes[moment] = vDSP.divide(notes[moment], sum) }
        }
    }

    /// The average between two times, in seconds.
    func average(from: Double, to: Double) -> [Float] {
        let first = min(max(0, Int(from * rate)), notes.count)
        let last = min(notes.count, max(first + 1, Int(to * rate)))
        var sum = [Float](repeating: 0, count: 12)
        guard first < last else { return sum }
        for moment in first..<last { vDSP.add(sum, notes[moment], result: &sum) }
        return vDSP.divide(sum, Float(last - first))
    }
}

/// What key a track is in, most likely first.
public struct Keys: Sendable {
    public struct Match: Sendable {
        public let key: Key
        /// How like that key it is, up to 1.
        public let likeness: Double
    }
    public let matches: [Match]
    /// Nil when there's nothing with a note to it.
    public var best: Key? { matches.first.flatMap { $0.likeness > 0.3 ? $0.key : nil } }

    public init(_ sound: Sound) throws { self.init(try Chroma(sound)) }

    /// How well each note fits a key, from its first: Krumhansl and Kessler,
    /// 1982.
    private static let major = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    init(_ chroma: Chroma) {
        var notes = [Double](repeating: 0, count: 12)
        for moment in chroma.notes { for note in 0..<12 { notes[note] += Double(moment[note]) } }
        let all = notes.reduce(0, +)
        guard all > 0 else {
            matches = []
            return
        }
        // The bass spends most of its time on the first note of the chord.
        let bass = Double(vDSP.sum(chroma.bass))
        for note in 0..<12 {
            notes[note] = notes[note] / all + (bass > 0 ? 0.3 * Double(chroma.bass[note]) / bass : 0)
        }
        matches = (0..<24).map { place in
            let (first, isMinor) = (place % 12, place >= 12)
            let profile = isMinor ? Self.minor : Self.major
            let turned = (0..<12).map { profile[($0 - first + 12) % 12] }
            return Match(key: Key(first, isMinor: isMinor), likeness: likeness(notes, turned))
        }
        .sorted { $0.likeness > $1.likeness }
    }
}

/// How alike two sets of numbers are, from -1 to 1.
func likeness(_ a: [Double], _ b: [Double]) -> Double {
    let (x, y) = (a.reduce(0, +) / Double(a.count), b.reduce(0, +) / Double(b.count))
    var (xy, xx, yy) = (0.0, 0.0, 0.0)
    for (a, b) in zip(a, b) {
        xy += (a - x) * (b - y)
        xx += (a - x) * (a - x)
        yy += (b - y) * (b - y)
    }
    return xx > 0 && yy > 0 ? xy / (xx * yy).squareRoot() : 0
}
