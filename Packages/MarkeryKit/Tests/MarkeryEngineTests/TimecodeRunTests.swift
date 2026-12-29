import AVFAudio
import MarkeryEngineCore
import Testing

@testable import MarkeryEngine
@testable import MarkeryModel

/// LTC from the engine, starting at a frame.
private func ltc(_ start: Timecode, seconds: Double, sampleRate: Int = 48_000) -> [Float] {
    let bench = Bench(rate: sampleRate, outputs: 3)
    mk_set_ltc(bench.engine, 2, Int32(start.rate.rawValue), Int32(start.frame), 0.5)
    mk_set_playing(bench.engine, true)
    var signal: [Float] = []
    var position: Int64 = 0
    while signal.count < Int(seconds * Double(sampleRate)) {
        while bench.feed(at: position) { position += 512 }
        signal += bench.render(1_024)[2]
    }
    return Array(signal[..<Int(seconds * Double(sampleRate))])
}

private func quiet(_ seconds: Double, sampleRate: Int = 48_000) -> [Float] {
    // a room's noise, not digital silence
    (0..<Int(seconds * Double(sampleRate))).map { _ in Float.random(in: -0.001...0.001) }
}

private func runs(in signal: [Float], sampleRate: Double = 48_000) -> [TimecodeRun] {
    var reader = LTCReader(rate: sampleRate)
    signal.withUnsafeBufferPointer { reader.read($0) }
    return TimecodeRun.runs(of: reader.frames)
}

@Test(arguments: TimecodeRate.allCases, [44_100, 48_000, 96_000])
func timecodeInAFileIsRead(rate: TimecodeRate, sampleRate: Int) throws {
    let hour = Timecode(hours: 1, minutes: 0, seconds: 0, frames: 0, rate: rate)
    let signal = quiet(2, sampleRate: sampleRate) + ltc(hour, seconds: 5, sampleRate: sampleRate)
    let found = runs(in: signal, sampleRate: Double(sampleRate))
    #expect(found.count == 1)
    let run = try #require(found.first)
    let fps = Double(Ticks.perSecond) / Double(rate.ticksPerFrame)
    #expect(run.first.rate == rate && abs(run.fps - fps) < 0.001)
    #expect(run.first.frame - hour.frame <= 1 && abs(run.start - 2) < 1.5 / fps && run.end > 6.9)
    #expect(run.offset == hour.frame - Int64((2 * fps).rounded()))
}

@Test func timecodeThatStopsOrJumpsIsShownAgain() {
    func at(_ text: String) -> Timecode { Timecode(text, rate: .fps25)! }
    let signal =
        ltc(at("01:00:00:00"), seconds: 4) + ltc(at("02:00:00:00"), seconds: 4) + quiet(2)
        + ltc(at("02:00:06:00"), seconds: 4) + quiet(2) + ltc(at("00:00:00:00"), seconds: 4)
    let found = runs(in: signal)
    // the third carries on as if it had never stopped, but there was a break
    #expect(found.map(\.offsetText) == ["01:00:00:00", "01:59:56:00", "01:59:56:00", "-00:00:16:00"])
    #expect(zip(found.map(\.start), [0, 4, 10, 16]).allSatisfy { abs($0 - $1) < 0.1 })
}

@Test func timecodeHoldsThroughAClick() {
    var signal = ltc(Timecode("10:00:00:00", rate: .fps30)!, seconds: 6)
    for i in 100_000..<100_400 { signal[i] = i % 7 < 3 ? 0.9 : -0.9 }
    // quiet, upside down, and with its corners rounded off, as off a tape
    var level: Float = 0
    signal = signal.map {
        level += ($0 * -0.05 - level) * 0.4
        return level
    }
    #expect(runs(in: signal).map(\.offsetText) == ["10:00:00:00"])
}

@Test func timecodeSlowedForFilmIsStillCounted() throws {
    // 24 played as a 48,048 Hz file at 48,000 is 23.976
    let run = try #require(runs(in: ltc(Timecode("01:00:00:00", rate: .fps24)!, seconds: 10, sampleRate: 48_048)).first)
    #expect(abs(run.fps - 24_000.0 / 1001) < 0.0001 && run.offsetText == "01:00:00:00")
}

@Test func musicHasNoTimecode() async throws {
    #expect(runs(in: (0..<480_000).map { sin(Float($0) * 0.13) * sin(Float($0) * 0.0007) }).isEmpty)
    let url = try makeStem(seconds: 1)
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try await TimecodeRun.read(url).isEmpty)
}

@Test func timecodeIsFoundOnEitherSide() async throws {
    let signal = ltc(Timecode("03:00:00:00", rate: .fps2997Drop)!, seconds: 3)
    let url = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(signal.count))!
    buffer.frameLength = buffer.frameCapacity
    for i in signal.indices {
        buffer.floatChannelData![0][i] = stemValue(Int64(i))
        buffer.floatChannelData![1][i] = signal[i]
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    #expect(try await TimecodeRun.read(url).map(\.offsetText) == ["03:00:00;00"])
}
