import AVFAudio
import Accelerate
import Foundation
import MarkeryModel

/// A song less its instrumental, which leaves the vocal.
public enum Vocal {
    /// The instrumental is of something else, or another mix of it.
    public struct DoesNotMatch: Error {}

    private static let piece = 1 << 18

    /// Writes a WAV that starts where the track does, as long as the song, and
    /// answers how loud its loudest moment is against the song's, in decibels.
    /// The two are lined up to the sample first, and their levels matched. Away
    /// from the main thread, and stops if the task it's in is cancelled.
    public static func write(
        _ song: MediaPart, without instrumental: MediaPart, to place: URL,
        progress: (Double) -> Void = { _ in }
    ) throws -> Double {
        let rate = Int(try AudioFile.about(song.url).rate)
        let whole = try Sound(song, rate)
        let music = try Sound(instrumental, rate)
        let late = try lag(of: music, behind: whole)
        progress(0.1)
        let level = try level(of: whole, over: music, late: late, each: rate / 2) { progress(0.1 + $0 * 0.4) }

        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        let made = try AVAudioFile(forWriting: place, settings: format.settings)
        // four tenths of a second, as it's measured for the stems that are split
        let frames = rate * 2 / 5
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        var (most, mostOfAll): (Float, Float) = (0, 0)
        for start in stride(from: 0, to: whole.length, by: frames) {
            try Task.checkCancellation()
            let count = min(frames, whole.length - start)
            let (a, b) = (try whole.read(start, count), try music.read(start + late, count))
            buffer.frameLength = AVAudioFrameCount(count)
            var (here, all): (Float, Float) = (0, 0)
            for side in 0..<2 {
                let voice = vDSP.add(multiplication: (b[side], -level), a[side])
                buffer.floatChannelData![side].update(from: voice, count: count)
                here += vDSP.sumOfSquares(voice)
                all += vDSP.sumOfSquares(a[side])
            }
            (most, mostOfAll) = (max(most, here), max(mostOfAll, all))
            try made.write(from: buffer)
            progress(0.5 + Double(start + count) / Double(whole.length) / 2)
        }
        return 10 * log10(Double(most + 1e-9) / Double(mostOfAll + 1e-9))
    }

    private struct Sound {
        let file: AudioFile
        var length: Int { Int(file.length) }

        init(_ part: MediaPart, _ rate: Int) throws { file = try AudioFile(part, sampleRate: rate) }

        func read(_ start: Int, _ count: Int) throws -> [[Float]] {
            var left = [Float](repeating: 0, count: count)
            var right = left
            try left.withUnsafeMutableBufferPointer { left in
                try right.withUnsafeMutableBufferPointer { right in
                    try file.read(
                        at: Int64(start), frames: count, left: left.baseAddress!, right: right.baseAddress!)
                }
            }
            return [left, right]
        }

        func mono(_ start: Int, _ count: Int) throws -> [Float] {
            let sides = try read(start, count)
            return vDSP.add(sides[0], sides[1])
        }
    }

    /// How many samples later the music is in its file than in the song's, from
    /// a few seconds of each at three places.
    private static func lag(of music: Sound, behind song: Sound) throws -> Int {
        let count = piece * 2
        guard
            let forward = vDSP.DFT(
                count: count, direction: .forward, transformType: .complexComplex, ofType: Float.self),
            let back = vDSP.DFT(count: count, direction: .inverse, transformType: .complexComplex, ofType: Float.self)
        else { throw DoesNotMatch() }
        let none = [Float](repeating: 0, count: count)
        let padding = [Float](repeating: 0, count: piece)
        var best = (lag: 0, alike: Float(0))
        for quarter in 1...3 {
            try Task.checkCancellation()
            let start = max(0, song.length * quarter / 4 - piece / 2)
            let (one, other) = (try song.mono(start, piece), try music.mono(start, piece))
            let size = (vDSP.sumOfSquares(one) * vDSP.sumOfSquares(other)).squareRoot()
            guard size > 0 else { continue }
            let a = forward.transform(inputReal: other + padding, inputImaginary: none)
            let b = forward.transform(inputReal: one + padding, inputImaginary: none)
            // a times the conjugate of b
            let real = vDSP.add(vDSP.multiply(a.real, b.real), vDSP.multiply(a.imaginary, b.imaginary))
            let imaginary = vDSP.subtract(vDSP.multiply(a.imaginary, b.real), vDSP.multiply(a.real, b.imaginary))
            let (place, top) = vDSP.indexOfMaximum(back.transform(inputReal: real, inputImaginary: imaginary).real)
            let alike = top / size / Float(count)
            if alike > best.alike { best = (Int(place) < piece ? Int(place) : Int(place) - count, alike) }
        }
        return best.lag
    }

    /// How much louder the music is in the song, going by the moments the two
    /// are most alike, when nobody's singing. Those have to be all but the same.
    private static func level(
        of song: Sound, over music: Sound, late: Int, each count: Int, _ progress: (Double) -> Void
    ) throws -> Float {
        var moments: [(alike: Float, level: Float, size: Float)] = []
        for start in stride(from: 0, to: max(0, song.length - count) + 1, by: count) {
            try Task.checkCancellation()
            let (a, b) = (try song.read(start, count), try music.read(start + late, count))
            let (own, other) = (
                vDSP.sumOfSquares(a[0]) + vDSP.sumOfSquares(a[1]), vDSP.sumOfSquares(b[0]) + vDSP.sumOfSquares(b[1])
            )
            let both = vDSP.dot(a[0], b[0]) + vDSP.dot(a[1], b[1])
            if own > 0, other > 0, both > 0 { moments.append((both * both / (own * other), both / other, other)) }
            progress(Double(start) / Double(song.length))
        }
        // near silence says nothing about either
        let usual = moments.map(\.size).reduce(0, +) / Float(max(1, moments.count))
        let closest = moments.filter { $0.size > usual / 100 }.sorted { $0.alike > $1.alike }
        let some = closest.prefix(max(1, closest.count / 10))
        guard let middle = some.dropFirst(some.count / 2).first, middle.alike > 0.99 else { throw DoesNotMatch() }
        return some.map(\.level).sorted()[some.count / 2]
    }
}
