import Accelerate

/// What's heard in each bar of a track, to compare them by.
public struct Bars: Sendable {
    /// Where each starts, in seconds, and where the last ends.
    public let edges: [Double]
    /// How loud each stem is in each bar, against how loud it gets.
    public private(set) var levels: [[Float]] = []
    /// How much there is of each note, in each half of each bar.
    public private(set) var notes: [[Float]] = []
    /// How loud the singing is in each, or nil if there's none to go by.
    public private(set) var voice: [Float]?
    /// How loud all of it is.
    public private(set) var whole: [Float] = []

    public var count: Int { max(0, edges.count - 1) }

    public init(edges: [Double]) { self.edges = edges }

    /// Adds a stem, and leaves it out if there's hardly anything in it.
    public mutating func add(_ level: [Float]?, isVoice: Bool) {
        guard let level else { return }
        levels.append(level)
        if isVoice { voice = voice.map { vDSP.maximum($0, level) } ?? level }
    }

    /// Listens to all of it at once, and to what has notes in it. Without a few
    /// stems, how loud the lows, the middle and the highs are has to do.
    public mutating func hear(_ mix: Sound, notes: Sound) throws {
        whole = Self.level(of: mix, in: edges) ?? [Float](repeating: 0, count: count)
        if levels.count < 3 { levels += try Self.bands(of: mix, in: edges).compactMap(Self.evened) }
        let chroma = try Chroma(notes)
        self.notes = zip(edges, edges.dropFirst()).map { from, to in
            let middle = (from + to) / 2
            return chroma.average(from: from, to: middle) + chroma.average(from: middle, to: to)
        }
    }

    /// How loud a sound is in each bar, or nil if it's as good as silent.
    public static func level(of sound: Sound, in edges: [Double]) -> [Float]? {
        evened(
            zip(edges, edges.dropFirst()).map { from, to -> Float in
                let first = min(max(0, Int(from * sound.rate)), sound.samples.count)
                let last = min(max(first, Int(to * sound.rate)), sound.samples.count)
                guard first < last else { return -120 }
                return 20 * log10(max(vDSP.rootMeanSquare(sound.samples[first..<last]), 1e-6))
            })
    }

    /// In decibels, for bands an octave or two wide.
    private static func bands(of sound: Sound, in edges: [Double]) throws -> [[Float]] {
        let spectrum = Spectrum(size: 2048)
        let width = sound.rate / Double(spectrum.size)
        let bands = zip([30, 150, 500, 2_000, 6_000], [150, 500, 2_000, 6_000, 14_000.0]).map { from, to in
            Int((from / width).rounded(.up))..<min(spectrum.size / 2, Int(to / width))
        }
        var levels = bands.map { _ in [Float]() }
        for (from, to) in zip(edges, edges.dropFirst()) {
            try Task.checkCancellation()
            var sums = bands.map { _ in Float(0) }
            let looks = 24
            for look in 0..<looks {
                let time = from + (to - from) * (Double(look) + 0.5) / Double(looks)
                spectrum.look(at: sound.samples, around: Int(time * sound.rate))
                for (place, band) in bands.enumerated() { sums[place] += vDSP.sumOfSquares(spectrum.loudness[band]) }
            }
            for place in bands.indices { levels[place].append(10 * log10(max(sums[place] / Float(looks), 1e-12))) }
        }
        return levels
    }

    /// From decibels to between 0 and a little over 1, against how loud it
    /// gets, or nil if it's as good as silent.
    private static func evened(_ all: [Float]) -> [Float]? {
        guard !all.isEmpty else { return nil }
        // Not its loudest, which could be one crash.
        let loud = all.sorted()[all.count * 9 / 10]
        guard loud > -55 else { return nil }
        return all.map { min(1.2, max(0, 1 + ($0 - loud) / 20)) }
    }
}
