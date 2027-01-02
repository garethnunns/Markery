import AVFAudio
import Accelerate
import Foundation
import MarkeryModel

/// A stem's sound as the track plays it, a stretch at a time.
public final class StemSound {
    private let file: AudioFile
    public var length: Int { Int(file.length) }

    public static func rate(of url: URL) throws -> Int { Int(try AudioFile.about(url).rate) }

    public init(_ part: MediaPart, rate: Int) throws { file = try AudioFile(part, sampleRate: rate) }

    /// The left and the right, with silence before it starts and past its end.
    public func read(_ start: Int, _ count: Int) throws -> [[Float]] {
        var left = [Float](repeating: 0, count: count)
        var right = left
        try left.withUnsafeMutableBufferPointer { left in
            try right.withUnsafeMutableBufferPointer { right in
                try file.read(at: Int64(start), frames: count, left: left.baseAddress!, right: right.baseAddress!)
            }
        }
        return [left, right]
    }
}

extension MediaPart {
    /// A stretch of sound, from so many samples into the track, for each side.
    public typealias Extra = (start: Int, sides: [[Float]])

    /// Writes the track's part of a file as a file of its own, that starts where
    /// the track does, with some sound added to it. Away from the main thread,
    /// and stops if the task it's in is cancelled.
    public func write(to place: URL, rate: Int? = nil, adding extras: [Extra] = []) throws {
        let rate = try rate ?? StemSound.rate(of: url)
        let sound = try StemSound(self, rate: rate)
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        let made = try AVAudioFile(forWriting: place, settings: format.settings)
        let size = 1 << 16
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)) else { return }
        for start in stride(from: 0, to: sound.length, by: size) {
            try Task.checkCancellation()
            let here = start..<min(start + size, sound.length)
            var sides = try sound.read(start, here.count)
            for extra in extras {
                for (side, samples) in extra.sides.enumerated() {
                    let both = here.clamped(to: extra.start..<extra.start + samples.count)
                    guard !both.isEmpty else { continue }
                    let (to, from) = (both.lowerBound - start, both.lowerBound - extra.start)
                    vDSP.add(
                        sides[side][to..<to + both.count], samples[from..<from + both.count],
                        result: &sides[side][to..<to + both.count])
                }
            }
            buffer.frameLength = AVAudioFrameCount(here.count)
            for side in 0..<2 { buffer.floatChannelData![side].update(from: sides[side], count: here.count) }
            try made.write(from: buffer)
        }
    }
}
