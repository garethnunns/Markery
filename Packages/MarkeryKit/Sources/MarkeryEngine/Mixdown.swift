import AVFAudio
import Accelerate
import Foundation
import MarkeryModel

extension MediaPart {
    /// Writes the track's part of a file as a file of its own, that starts where
    /// the track does. Away from the main thread, and stops if the task it's in
    /// is cancelled.
    public func write(to place: URL) throws {
        let rate = Int(try AudioFile.about(url).rate)
        let file = try AudioFile(self, sampleRate: rate)
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        let made = try AVAudioFile(forWriting: place, settings: format.settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return }
        var position: Int64 = 0
        while position < file.length {
            try Task.checkCancellation()
            let frames = Int(min(65_536, file.length - position))
            try file.read(
                at: position, frames: frames, left: buffer.floatChannelData![0], right: buffer.floatChannelData![1])
            buffer.frameLength = AVAudioFrameCount(frames)
            try made.write(from: buffer)
            position += Int64(frames)
        }
    }
}

/// Files mixed to one channel, to be analysed.
public enum Mixdown {
    /// As long as the longest. Away from the main thread, and stops if the task
    /// it's in is cancelled.
    public static func read(_ files: [(part: MediaPart, gain: Double)], rate: Int) async throws -> [Float] {
        try await withThrowingTaskGroup(of: [Float].self) { group in
            var waiting = files[...]
            // A few at a time, as each is all of a track.
            for _ in 0..<min(4, files.count) {
                let file = waiting.removeFirst()
                group.addTask { try one(file.part, Float(file.gain), rate) }
            }
            var mix: [Float] = []
            while let next = try await group.next() {
                if let file = waiting.popFirst() { group.addTask { try one(file.part, Float(file.gain), rate) } }
                let (long, short) = mix.count >= next.count ? (mix, next) : (next, mix)
                mix = long
                mix.withUnsafeMutableBufferPointer { mix in
                    guard let to = mix.baseAddress, !short.isEmpty else { return }
                    vDSP_vadd(to, 1, short, 1, to, 1, vDSP_Length(short.count))
                }
            }
            return mix
        }
    }

    private static func one(_ part: MediaPart, _ gain: Float, _ rate: Int) throws -> [Float] {
        let file = try AudioFile(part, sampleRate: rate)
        var mono = [Float](repeating: 0, count: Int(file.length))
        let size = 1 << 16
        var (left, right) = ([Float](repeating: 0, count: size), [Float](repeating: 0, count: size))
        var position = 0
        while position < mono.count {
            try Task.checkCancellation()
            let frames = min(size, mono.count - position)
            try left.withUnsafeMutableBufferPointer { left in
                try right.withUnsafeMutableBufferPointer { right in
                    try file.read(
                        at: Int64(position), frames: frames, left: left.baseAddress!, right: right.baseAddress!)
                    mono.withUnsafeMutableBufferPointer {
                        var half = gain / 2
                        vDSP_vasm(
                            left.baseAddress!, 1, right.baseAddress!, 1, &half, $0.baseAddress! + position, 1,
                            vDSP_Length(frames))
                    }
                }
            }
            position += frames
        }
        return mono
    }
}
