import Accelerate

/// One channel of sound, to look into.
public struct Sound: Sendable {
    public let samples: [Float]
    public let rate: Double
    public var length: Double { Double(samples.count) / rate }

    public init(_ samples: [Float], rate: Double) { (self.samples, self.rate) = (samples, rate) }

    /// At a quarter of the rate, for what's only in the lower notes.
    var quartered: Sound {
        let taps = 64
        let edge = 0.21 / 2
        var filter = (0..<taps).map { tap -> Float in
            let x = Double(tap) - Double(taps - 1) / 2
            let window = 0.5 - 0.5 * cos(2 * .pi * (Double(tap) + 0.5) / Double(taps))
            return Float(sin(2 * .pi * edge * x) / (.pi * x) * window)
        }
        filter = vDSP.divide(filter, vDSP.sum(filter))
        // half the filter each side, so that nothing moves
        let half = [Float](repeating: 0, count: taps / 2)
        let padded = half + samples + half
        let count = samples.count / 4
        guard count > 0 else { return Sound([], rate: rate / 4) }
        var out = [Float](repeating: 0, count: count)
        vDSP_desamp(padded, 4, filter, &out, vDSP_Length(count), vDSP_Length(taps))
        return Sound(out, rate: rate / 4)
    }
}

/// How loud each frequency is in a short stretch of sound.
final class Spectrum {
    let size: Int
    private let log2: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imaginary: [Float]
    private(set) var loudness: [Float]

    init(size: Int) {
        self.size = size
        log2 = vDSP_Length(size.trailingZeroBitCount)
        setup = vDSP_create_fftsetup(log2, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        windowed = [Float](repeating: 0, count: size)
        real = [Float](repeating: 0, count: size / 2)
        imaginary = real
        loudness = real
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Around `middle`, with silence before the start and past the end. A full
    /// scale tone comes out as 1.
    func look(at samples: [Float], around middle: Int) {
        let first = middle - size / 2
        let (from, to) = (max(0, first), min(samples.count, first + size))
        guard from < to else { return vDSP.fill(&loudness, with: 0) }
        if to - from < size { vDSP.fill(&windowed, with: 0) }
        samples.withUnsafeBufferPointer { samples in
            window.withUnsafeBufferPointer { window in
                windowed.withUnsafeMutableBufferPointer {
                    vDSP_vmul(
                        samples.baseAddress! + from, 1, window.baseAddress! + from - first, 1,
                        $0.baseAddress! + from - first, 1, vDSP_Length(to - from))
                }
            }
        }
        let half = vDSP_Length(size / 2)
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                windowed.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, half)
                }
                vDSP_fft_zrip(setup, &split, 1, log2, FFTDirection(FFT_FORWARD))
                // The highest is packed in with the lowest, and neither is wanted.
                (split.realp[0], split.imagp[0]) = (0, 0)
                loudness.withUnsafeMutableBufferPointer { vDSP_zvabs(&split, 1, $0.baseAddress!, 1, half) }
            }
        }
        vDSP.multiply(2 / Float(size), loudness, result: &loudness)
    }
}

/// How much sound starts at each moment: what's louder than just before, in
/// each of a set of bands, added up.
struct Flux {
    /// Moments a second.
    static let rate = 100.0
    var all: [Float] = []
    /// Below 150 Hz, where kicks are, and above 1.5 kHz, where snares and hats
    /// are.
    var low: [Float] = []
    var high: [Float] = []

    init(_ sound: Sound) throws {
        let spectrum = Spectrum(size: 2048)
        let hop = sound.rate / Self.rate
        let width = sound.rate / Double(spectrum.size)
        // Twelve bands an octave, or as near as the lowest can be.
        var edges: [Int] = []
        var frequency = 30.0
        while frequency < min(16_000, sound.rate / 2.2) {
            let bin = Int((frequency / width).rounded())
            if bin > edges.last ?? 0 { edges.append(bin) }
            frequency *= pow(2, 1 / 12.0)
        }
        guard edges.count > 3 else { return }
        let bands = edges.count - 1
        let lows = edges.firstIndex { Double($0) * width >= 150 } ?? 0
        let highs = edges.firstIndex { Double($0) * width >= 1_500 } ?? bands
        let count = Int((sound.length * Self.rate).rounded(.up)) + 1
        let loudest = max(vDSP.maximumMagnitude(sound.samples), 1e-6)
        // Two back, so that a sound that takes a few moments to start counts.
        let lag = 2
        var past = [[Float]](repeating: [Float](repeating: 0, count: bands + 2), count: lag)
        var now = past[0]
        var rise = [Float](repeating: 0, count: bands)
        for moment in 0..<count {
            if moment % 1_000 == 0 { try Task.checkCancellation() }
            spectrum.look(at: sound.samples, around: Int(Double(moment) * hop))
            spectrum.loudness.withUnsafeBufferPointer { bins in
                for band in 0..<bands {
                    var sum: Float = 0
                    vDSP_sve(
                        bins.baseAddress! + edges[band], 1, &sum, vDSP_Length(edges[band + 1] - edges[band]))
                    now[band + 1] = log1pf(1_000 * sum / loudest)
                }
            }
            let before = past[moment % lag]
            for band in 0..<bands {
                // Its neighbours too, so that vibrato isn't a lot of starts.
                rise[band] = max(0, now[band + 1] - max(before[band], before[band + 1], before[band + 2]))
            }
            past[moment % lag] = now
            low.append(vDSP.sum(rise[..<lows]) / Float(max(1, lows)))
            high.append(highs < bands ? vDSP.sum(rise[highs...]) / Float(bands - highs) : 0)
            all.append(vDSP.sum(rise) / Float(bands))
        }
    }
}

/// The average of what's around each one.
func smoothed(_ values: [Float], before: Int, after: Int) -> [Float] {
    var sums: [Double] = [0]
    sums.reserveCapacity(values.count + 1)
    for value in values { sums.append(sums.last! + Double(value)) }
    return values.indices.map {
        let (from, to) = (max(0, $0 - before), min(values.count, $0 + after + 1))
        return Float((sums[to] - sums[from]) / Double(to - from))
    }
}
