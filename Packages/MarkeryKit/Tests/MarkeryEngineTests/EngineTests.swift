import Foundation
import MarkeryEngineCore
import Testing

@testable import MarkeryEngine
@testable import MarkeryModel

/// 5 ms at 48 kHz: how long a fade takes.
private let fade = 240

@Test func mixesTracksToTheirOutputs() {
    let bench = Bench(tracks: 3, outputs: 6)
    mk_set_track_output(bench.engine, 0, 0)
    mk_set_track_output(bench.engine, 1, 0)
    mk_set_track_output(bench.engine, 2, 4)
    bench.feed(at: 0) { track, _ in [0.1, 0.2, 0.4][track] }
    mk_set_playing(bench.engine, true)
    let out = bench.render(512)
    for (output, level) in [0.3, -0.3, 0, 0, 0.4, -0.4].enumerated() {
        #expect(out[output][fade...].allSatisfy { abs($0 - Float(level)) < 1e-6 }, "output \(output)")
    }
}

@Test func nothingEverJumps() {
    let bench = Bench(ring: 32)
    for block in 0..<20 { bench.feed(at: Int64(block * 512)) { _, _ in 1 } }
    var heard: [Float] = []
    mk_set_playing(bench.engine, true)
    heard += bench.render(1_000)[0]
    mk_set_track_gain(bench.engine, 0, 0.25)
    heard += bench.render(1_000)[0]
    mk_set_playing(bench.engine, false)
    heard += bench.render(1_000)[0]
    heard += bench.render(1_000)[0]
    let worst = zip(heard, heard.dropFirst()).map { abs($0 - $1) }.max()!
    #expect(worst <= 1 / Float(fade) + 1e-4)
    #expect(heard[900] == 1)
    #expect(abs(heard[1_900] - 0.25) < 1e-4)
    #expect(heard.last == 0)
    #expect(!mk_status(bench.engine).playing)
}

@Test func blocksOfAnyLengthJoinWithoutAGap() {
    let bench = Bench(ring: 32)
    // a loop of 700 samples, which no block or render length divides
    var at: Int64 = 0
    for _ in 0..<20 {
        let frames = min(512, 700 - at)
        bench.feed(at: at, frames: Int(frames)) { _, p in Float(p) / 1_000 }
        at = (at + frames) % 700
    }
    mk_set_playing(bench.engine, true)
    var heard: [Float] = []
    for frames in [64, 333, 512, 1_000, 1, 700] { heard += bench.render(frames)[0] }
    #expect((fade..<heard.count).first { abs(heard[$0] - Float($0 % 700) / 1_000) >= 1e-6 } == nil)
    #expect(mk_status(bench.engine).underruns == 0)
}

@Test func aJumpDropsWhatWasReadAheadEvenWhenStopped() {
    let bench = Bench(ring: 4)
    while bench.feed(at: 0, value: { _, _ in 0.9 }) {}
    let generation = mk_flush(bench.engine)
    _ = bench.render(64)
    #expect(bench.feed(at: 9_600, generation: generation) { _, _ in 0.1 })
    _ = bench.render(64)
    #expect(mk_status(bench.engine).position == 9_600)
    mk_set_playing(bench.engine, true)
    let out = bench.render(512)[0]
    #expect(out.max()! <= 0.1001)
}

@Test func runningDryIsCountedAndTheEndIsNot() {
    let dry = Bench()
    dry.feed(at: 0)
    mk_set_playing(dry.engine, true)
    _ = dry.render(1_024)
    #expect(mk_status(dry.engine).underruns == 1)

    let ended = Bench()
    ended.feed(at: 0, last: true)
    mk_set_playing(ended.engine, true)
    _ = ended.render(1_024)
    _ = ended.render(1_024)
    #expect(mk_status(ended.engine).underruns == 0)
    #expect(!mk_status(ended.engine).playing)
}

@Test(arguments: TimecodeRate.allCases, [44_100, 48_000, 96_000])
func ltcReadsBackFrameByFrame(rate: TimecodeRate, sampleRate: Int) {
    // across the hour, where all the digits move and drop frame doesn't drop
    let start = Timecode(hours: 9, minutes: 58, seconds: 57, frames: 0, rate: rate)
    let bench = Bench(rate: sampleRate, outputs: 3)
    mk_set_ltc(bench.engine, 2, Int32(rate.rawValue), Int32(start.frame), 0.5)
    mk_set_playing(bench.engine, true)
    var signal: [Float] = []
    var position: Int64 = 0
    while position < Int64(sampleRate * 65) {
        while bench.feed(at: position) { position += 512 }
        signal += bench.render(1_024)[2]
    }
    let frames = decodeLTC(signal, sampleRate: Double(sampleRate), rate: rate)
    #expect(frames.count > Int(64 * rate.nominal) - 2)
    // reading begins with the first edge after the start, so a frame may go by
    let first = Timecode(frames[0].label, rate: rate)!.frame
    #expect(first - start.frame <= 1)
    let wrong = frames.enumerated().first { i, frame in
        frame.label != Timecode(frame: first + Int64(i), rate: rate).description || frame.drop != rate.isDrop
    }
    #expect(wrong == nil)
}

@Test func ltcFollowsTheTimelineRoundALoop() {
    let bench = Bench(ring: 64)
    let rate = TimecodeRate.fps25
    mk_set_ltc(bench.engine, 0, Int32(rate.rawValue), 0, 0.5)
    mk_set_playing(bench.engine, true)
    // one second, twice: 48,000 isn't a whole number of blocks
    var signal: [Float] = []
    for _ in 0..<2 {
        for at in stride(from: Int64(0), to: 48_000, by: 512) {
            bench.feed(at: at, frames: Int(min(512, 48_000 - at)))
            signal += bench.render(Int(min(512, 48_000 - at)))[0]
        }
    }
    let frames = decodeLTC(signal, sampleRate: 48_000, rate: rate).map { Timecode($0.label, rate: rate)!.frame }
    // the last of one round isn't followed by a sync word, so 23 may be all it reads
    #expect(frames.contains(23))
    #expect(frames.filter { $0 == 5 }.count == 2)
}

@Test(arguments: [1, 2] as [UInt32])
func playerReadsFilesAndLoopsToTheSample(channels: UInt32) async throws {
    let url = try makeStem(seconds: 1, channels: channels)
    defer { try? FileManager.default.removeItem(at: url) }
    let player = try Player(stems: [url], sampleRate: 48_000, outputs: 2, readAhead: 0.2)
    defer { player.close() }
    #expect(player.length == 48_000)
    player.setLoop(10_000..<20_001)
    player.seek(to: 9_000)
    player.play()

    let heard = try await render(player, frames: 40_000)
    let start = try #require(heard.firstIndex { $0 != 0 })
    var expected: Int64 = 9_000
    var wrong = 0
    for i in start..<heard.count {
        if i - start >= fade, abs(heard[i] - stemValue(expected)) >= 1e-5 { wrong += 1 }
        expected = expected == 20_000 ? 10_000 : expected + 1
    }
    #expect(wrong == 0)
    #expect(player.status.underruns == 0)
}

@Test func playerStopsAtTheEndAndPlaysAgain() async throws {
    let url = try makeStem(seconds: 0.1)
    defer { try? FileManager.default.removeItem(at: url) }
    let player = try Player(stems: [url], sampleRate: 48_000, outputs: 2)
    defer { player.close() }
    for _ in 0..<2 {
        player.seek(to: 0)
        player.play()
        let heard = try await render(player, frames: 9_600)
        #expect(heard.contains { $0 > 0.01 })
        #expect(!player.status.isPlaying)
    }
    #expect(player.status.underruns == 0)
}

@Test func aFileThatIsntAudioSaysSo() {
    #expect(throws: AudioError.self) {
        try Player(stems: [URL(filePath: "/etc/hosts")], sampleRate: 48_000, outputs: 2)
    }
}

/// Renders a player as a device would, a little slower than it can read.
private func render(_ player: Player, frames: Int) async throws -> [Float] {
    let left = UnsafeMutablePointer<Float>.allocate(capacity: 512)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: 512)
    defer {
        left.deallocate()
        right.deallocate()
    }
    var heard: [Float] = []
    try await Task.sleep(for: .milliseconds(100))
    while heard.count < frames {
        mk_render(player.engine, [left, right], 512, 0)
        heard += UnsafeBufferPointer(start: left, count: 512)
        try await Task.sleep(for: .milliseconds(5))
    }
    return heard
}
