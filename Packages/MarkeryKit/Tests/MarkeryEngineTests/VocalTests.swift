import AVFAudio
import Foundation
import MarkeryModel
import Testing

@testable import MarkeryEngine

/// Noise for the music, and a tone for the voice from 4 to 6 seconds.
private func music(_ seed: UInt64) -> [Float] {
    var state = seed
    return (0..<480_000).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Int32(truncatingIfNeeded: state >> 32)) / Float(Int32.max) * 0.3
    }
}
private func voice(_ at: Int) -> Float { (192_000..<288_000).contains(at) ? 0.4 * sin(Float(at) * 0.05) : 0 }

private func write(_ sound: [Float], to url: URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sound.count))!
    buffer.frameLength = AVAudioFrameCount(sound.count)
    for side in 0..<2 { buffer.floatChannelData![side].update(from: sound, count: sound.count) }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
}

@Test(arguments: [0, 1_234, -777]) func theVocalIsWhatTheInstrumentalHasNot(late: Int) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let (song, other, out) = (
        folder.appending(path: "song.wav"), folder.appending(path: "other.wav"), folder.appending(path: "out.wav")
    )
    let music = music(1)
    try write(music.indices.map { music[$0] + voice($0) }, to: song)
    // quieter, and starting sooner or later
    let moved = late >= 0 ? [Float](repeating: 0, count: late) + music : Array(music.dropFirst(-late))
    try write(moved.map { $0 * 0.8 }, to: other)
    let loudest = try Vocal.write(MediaPart(song), without: MediaPart(other), to: out)
    #expect(loudest > -6 && loudest < 0)

    let made = try AVAudioFile(forReading: out)
    #expect(made.length == 480_000)
    let buffer = AVAudioPCMBuffer(pcmFormat: made.processingFormat, frameCapacity: 480_000)!
    try made.read(into: buffer)
    // the end has no music under it, if that started sooner
    let worst = (1_000..<479_000).map { abs(buffer.floatChannelData![0][$0] - voice($0)) }.max()!
    #expect(worst < 0.002)

    try write(MarkeryEngineTests.music(2), to: other)
    #expect(throws: Vocal.DoesNotMatch.self) {
        try Vocal.write(MediaPart(song), without: MediaPart(other), to: out)
    }
}
