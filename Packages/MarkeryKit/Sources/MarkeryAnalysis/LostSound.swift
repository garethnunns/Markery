import Accelerate

/// The sound of hits that splitting a song left in the other stems, to take out
/// of those and put back in the drum's own.
///
/// What a hit should sound like comes from the ones the stem has. Of each
/// frequency, as much as it's short of is moved, and no more than is there, so
/// the stems still add up to what they did.
public struct LostSound {
    /// A stretch of sound to add to a stem, for each of its channels.
    public struct Piece: Sendable {
        public var start: Int
        public var channels: [[Float]]

        /// How much sound there is in it.
        public var size: Float { channels.reduce(0) { $0 + vDSP.sumOfSquares($1) } }
        public func times(_ level: Float) -> [[Float]] { channels.map { vDSP.multiply(level, $0) } }
    }
    /// Reads a stem: so many samples from there, for each channel, with silence
    /// past its ends.
    public typealias Reader = (_ start: Int, _ count: Int) throws -> [[Float]]

    private let size: Int
    private var hop: Int { size / 8 }
    private let frames: Int
    private let fourier: Fourier
    private let stem: Reader
    private let rate: Double
    /// How loud each frequency is, from just before each of the stem's own hits
    /// until it has died away.
    private var own: [[Float]] = []
    private static let before = 4

    /// Given some of the stem's own hits.
    public init(of stem: @escaping Reader, like hits: [Double], rate: Double) throws {
        size = 1 << Int(log2(rate * 0.0233).rounded())
        frames = Int(0.34 * rate) / (size / 8)
        fourier = Fourier(size)
        (self.stem, self.rate) = (stem, rate)
        let some = hits.count <= 120 ? hits : (0..<120).map { hits[$0 * hits.count / 120] }
        own = try some.map { hit in
            try Task.checkCancellation()
            return loudness(of: try spectra(stem, at: hit))
        }
    }

    /// What to take from each of the others and add to the stem, for a hit at a
    /// time. It stops short of the next, as that's moved as well.
    public func pieces(at time: Double, until next: Double?, from others: [Reader]) throws -> [Piece] {
        let there = try spectra(stem, at: time)
        let parts = try others.map { try spectra($0, at: time) }
        var whole = parts.first ?? there
        for part in parts.dropFirst() { whole.add(part) }
        let has = loudness(of: there)
        let left = loudness(of: whole)
        var mask = wanted(having: has, and: left)
        vDSP.subtract(mask, has, result: &mask)
        vDSP.threshold(mask, to: 0, with: .clampToThreshold, result: &mask)
        vDSP.divide(mask, vDSP.add(1e-9, smoothed(left)), result: &mask)
        vDSP.clip(mask, to: 0...1, result: &mask)
        let end = next.map { Int(($0 - time) * rate) / hop + Self.before - 4 } ?? frames
        for frame in 0..<frames {
            // a little before it starts, as each frame hears that far ahead
            let fade = frame == 0 ? 0 : min(1, max(0, Float(min(end, frames) - frame) / 12))
            for bin in 0..<size / 2 { mask[frame * size / 2 + bin] *= fade }
        }
        let start = first(of: time)
        return parts.map { Piece(start: start, channels: $0.sound(with: mask, fourier, hop)) }
    }

    /// The middle one of those that sound most like what's there.
    private func wanted(having has: [Float], and left: [Float]) -> [Float] {
        let all = vDSP.add(has, left)
        let likely = own.map { one -> (Float, [Float]) in
            (vDSP.dot(one, all) / max(1e-9, vDSP.sumOfSquares(one).squareRoot()), one)
        }
        let nearest = likely.sorted { $0.0 > $1.0 }.prefix(9).map(\.1)
        guard let count = nearest.first?.count else { return has }
        var middle = [Float](repeating: 0, count: count)
        for place in 0..<count { middle[place] = nearest.map { $0[place] }.sorted()[nearest.count / 2] }
        return smoothed(middle)
    }

    private func first(of time: Double) -> Int { Int((time * rate).rounded()) - size / 2 - Self.before * hop }

    private func spectra(_ reader: Reader, at time: Double) throws -> Spectra {
        let sound = try reader(first(of: time), (frames - 1) * hop + size)
        return Spectra(sound, frames: frames, fourier, hop)
    }

    /// Of its channels together.
    private func loudness(of spectra: Spectra) -> [Float] {
        var sum = [Float](repeating: 0, count: frames * size / 2)
        for channel in spectra.channels {
            vDSP.add(sum, vDSP.hypot(channel.real, channel.imaginary), result: &sum)
        }
        return vDSP.divide(sum, Float(max(1, spectra.channels.count)))
    }

    /// Each with the two either side of it, in frequency.
    private func smoothed(_ values: [Float]) -> [Float] {
        let bins = size / 2
        var out = values
        for frame in 0..<frames {
            let row = frame * bins
            for bin in 0..<bins {
                let (from, to) = (max(0, bin - 2), min(bins - 1, bin + 2))
                var sum: Float = 0
                for near in from...to { sum += values[row + near] }
                out[row + bin] = sum / Float(to - from + 1)
            }
        }
        return out
    }
}

/// A sound as frequencies, a moment at a time.
private struct Spectra {
    /// Each a row of frequencies for each moment.
    var channels: [(real: [Float], imaginary: [Float])]
    private let frames: Int

    init(_ sound: [[Float]], frames: Int, _ fourier: Fourier, _ hop: Int) {
        self.frames = frames
        channels = sound.map { channel in
            var (real, imaginary) = ([Float](), [Float]())
            for frame in 0..<frames {
                let (a, b) = fourier.forward(channel[frame * hop..<frame * hop + fourier.size])
                real += a
                imaginary += b
            }
            return (real, imaginary)
        }
    }

    mutating func add(_ other: Spectra) {
        for (place, channel) in other.channels.enumerated() {
            vDSP.add(channels[place].real, channel.real, result: &channels[place].real)
            vDSP.add(channels[place].imaginary, channel.imaginary, result: &channels[place].imaginary)
        }
    }

    /// As much of it as the mask says.
    func sound(with mask: [Float], _ fourier: Fourier, _ hop: Int) -> [[Float]] {
        let bins = fourier.size / 2
        return channels.map { channel in
            let (real, imaginary) = (vDSP.multiply(channel.real, mask), vDSP.multiply(channel.imaginary, mask))
            var out = [Float](repeating: 0, count: (frames - 1) * hop + fourier.size)
            for frame in 0..<frames {
                let row = frame * bins..<(frame + 1) * bins
                let part = fourier.back(Array(real[row]), Array(imaginary[row]))
                let place = frame * hop..<frame * hop + fourier.size
                vDSP.add(out[place], part, result: &out[place])
            }
            // eight frames lie over each moment, and their windows add up to three
            return vDSP.divide(out, 3)
        }
    }
}

/// Between a stretch of sound and its frequencies, with a window each way.
private struct Fourier {
    let size: Int
    private let window: [Float]
    private let there: vDSP.DiscreteFourierTransform<Float>
    private let andBack: vDSP.DiscreteFourierTransform<Float>
    private let none: [Float]

    init(_ size: Int) {
        self.size = size
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        none = [Float](repeating: 0, count: size)
        func transform(_ direction: vDSP.FourierTransformDirection) -> vDSP.DiscreteFourierTransform<Float> {
            // the size is always a power of two, which it can do
            try! vDSP.DiscreteFourierTransform(
                count: size, direction: direction, transformType: .complexComplex, ofType: Float.self)
        }
        (there, andBack) = (transform(.forward), transform(.inverse))
    }

    func forward(_ sound: ArraySlice<Float>) -> ([Float], [Float]) {
        let (real, imaginary) = there.transform(real: vDSP.multiply(sound, window), imaginary: none)
        return (Array(real[..<(size / 2)]), Array(imaginary[..<(size / 2)]))
    }

    /// The real part of twice the lower half is the whole of it.
    func back(_ real: [Float], _ imaginary: [Float]) -> [Float] {
        var (a, b) = (real, imaginary)
        a[0] /= 2
        (a, b) = (a + none[..<(size / 2)], b + none[..<(size / 2)])
        let sound = andBack.transform(real: a, imaginary: b).real
        return vDSP.multiply(vDSP.multiply(2 / Float(size), sound), window)
    }
}
