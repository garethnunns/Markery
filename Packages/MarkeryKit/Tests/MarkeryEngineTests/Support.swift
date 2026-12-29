import AVFAudio
import Foundation
import MarkeryEngineCore

@testable import MarkeryModel

/// An engine rendered by hand, with no device.
final class Bench {
    let engine: OpaquePointer
    let outputs: Int
    let tracks: Int

    init(rate: Int = 48_000, tracks: Int = 1, outputs: Int = 2, ring: Int = 16) {
        engine = mk_create(Int32(rate), Int32(tracks), Int32(outputs), Int32(ring))!
        self.outputs = outputs
        self.tracks = tracks
    }

    deinit { mk_destroy(engine) }

    /// Commits a block where each track's left is `value(track, position)`,
    /// and its right the same, negative.
    @discardableResult
    func feed(
        at position: Int64, frames: Int = 512, generation: UInt32 = 0, last: Bool = false,
        value: (Int, Int64) -> Float = { _, _ in 0 }
    ) -> Bool {
        guard let block = mk_begin_block(engine) else { return false }
        for track in 0..<tracks {
            for i in 0..<frames {
                let v = value(track, position + Int64(i))
                block[track * 1024 + i] = v
                block[track * 1024 + 512 + i] = -v
            }
        }
        mk_commit_block(engine, position, Int32(frames), generation, last)
        return true
    }

    func render(_ frames: Int) -> [[Float]] {
        let planes = (0..<outputs).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: frames) }
        defer { for plane in planes { plane.deallocate() } }
        mk_render(engine, planes, Int32(frames), 0)
        return planes.map { Array(UnsafeBufferPointer(start: $0, count: frames)) }
    }
}

/// Reads LTC the way a console does, from the signal's edges alone.
func decodeLTC(_ signal: [Float], sampleRate: Double, rate: TimecodeRate) -> [(label: String, drop: Bool)] {
    let fps = Double(Ticks.perSecond) / Double(rate.ticksPerFrame)
    let bitLength = sampleRate / fps / 80
    var edges: [Double] = []
    for i in 1..<signal.count where (signal[i - 1] < 0) != (signal[i] < 0) {
        edges.append(Double(i - 1) + Double(signal[i - 1] / (signal[i - 1] - signal[i])))
    }
    var bits: [Bool] = []
    var i = 1
    while i < edges.count {
        if edges[i] - edges[i - 1] > bitLength * 0.75 {
            bits.append(false)
            i += 1
        } else {
            bits.append(true)
            i += 2
        }
    }
    let sync = [false, false] + Array(repeating: true, count: 12) + [false, true]
    var frames: [(String, Bool)] = []
    var at = 0
    while at + 80 <= bits.count {
        guard Array(bits[(at + 64)..<(at + 80)]) == sync else {
            at += 1
            continue
        }
        func number(_ start: Int, _ count: Int) -> Int {
            (0..<count).reduce(0) { $0 | (bits[at + start + $1] ? 1 << $1 : 0) }
        }
        let places = [(48, 56, 2), (32, 40, 3), (16, 24, 3), (0, 8, 2)]
        let fields = places.map { number($0.0, 4) + 10 * number($0.1, $0.2) }
        let text = fields.map { $0 < 10 ? "0\($0)" : "\($0)" }
        frames.append((text[0...2].joined(separator: ":") + (bits[at + 10] ? ";" : ":") + text[3], bits[at + 10]))
        at += 80
    }
    return frames.map { (label: $0.0, drop: $0.1) }
}

/// A stereo file whose samples say where they are: a slow ramp on the left.
func makeStem(seconds: Double, rate: Double = 48_000, channels: AVAudioChannelCount = 2) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString).wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
    let file = try AVAudioFile(
        forWriting: url,
        settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        ])
    let frames = Int(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = buffer.frameCapacity
    for channel in 0..<Int(channels) {
        for i in 0..<frames { buffer.floatChannelData![channel][i] = stemValue(Int64(i)) * (channel == 0 ? 1 : -1) }
    }
    try file.write(from: buffer)
    return url
}

func stemValue(_ position: Int64) -> Float { Float(position % 65_536) / 131_072 }
