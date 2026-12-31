import CoreAudio
import Foundation
import MarkeryEngineCore
import Testing

@testable import MarkeryEngine
@testable import MarkeryModel

/// 5 ms at 48 kHz: how long a fade takes.
private let fade = 240

@Test func mixesTracksToTheirOutputs() {
    let bench = Bench(stems: 3, outputs: 6)
    mk_set_stem_output(bench.engine, 0, 0)
    mk_set_stem_output(bench.engine, 1, 0)
    mk_set_stem_output(bench.engine, 2, 4)
    bench.feed(at: 0) { stem, _ in [0.1, 0.2, 0.4][stem] }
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
    mk_set_stem_gain(bench.engine, 0, 0.25)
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

@Test func aMutedStemIsStillMeasured() {
    let bench = Bench(stems: 2, ring: 32)
    for block in 0..<4 { bench.feed(at: Int64(block * 512)) { stem, _ in stem == 0 ? 0.5 : -0.25 } }
    mk_set_stem_gain(bench.engine, 0, 0)
    mk_set_stem_output(bench.engine, 1, -1)
    #expect(mk_take_stem_peak(bench.engine, 0, 0) == 0)
    mk_set_playing(bench.engine, true)
    _ = bench.render(1_000)
    #expect(mk_take_stem_peak(bench.engine, 0, 0) == 0.5 && mk_take_stem_peak(bench.engine, 1, 1) == 0.25)
    #expect(mk_take_stem_peak(bench.engine, 0, 0) == 0, "it starts again once it's taken")
    #expect(mk_take_stem_peak(bench.engine, 0, 1) == 0.5, "the other side hasn't been")
    #expect(mk_take_stem_peak(bench.engine, 2, 0) == 0 && mk_take_stem_peak(bench.engine, 0, 2) == 0)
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

@Test func theTimelineWaitsForACountIn() {
    let bench = Bench(ring: 8)
    mk_set_ltc(bench.engine, 1, 1, 0, 0.5)
    let block = mk_begin_block(bench.engine)!
    for i in 0..<1024 { block[i] = 0.5 }
    mk_commit_wait(bench.engine, 4_800, 300, 0)
    for at in [4_800, 5_312] { bench.feed(at: Int64(at)) { _, _ in 0.25 } }
    mk_set_playing(bench.engine, true)
    var out = bench.render(256)
    // it's heard, and it isn't playing yet
    #expect(out[0][255] == 0.5 && out[1].allSatisfy { $0 == 0 })
    #expect(!mk_status(bench.engine).playing && mk_status(bench.engine).position == 4_800)
    out = bench.render(256)
    let status = mk_status(bench.engine)
    #expect(status.playing && status.position == 4_800)
    // it starts 44 samples in, and says when that is
    #expect(abs(Double(status.hostTime) / AudioGetHostClockFrequency() - 44.0 / 48_000) < 1e-6)
    #expect(out[1][..<44].allSatisfy { $0 == 0 } && out[1][44...].contains { $0 != 0 })
    _ = bench.render(256)
    #expect(mk_status(bench.engine).position == 4_800 + 212)
}

@Test func theMetronomeCountsInAndGoesRound() async throws {
    let url = try makeStem(seconds: 1)
    defer { try? FileManager.default.removeItem(at: url) }
    let player = try Player(stems: [url], sampleRate: 48_000, outputs: 2, readAhead: 0.2)
    defer { player.close() }
    player.setGain(0, stem: 0)
    // four to a second, and a bar before the track too
    player.setClicks((-4..<4).map { .init(position: Int64($0) * 12_000, isBar: $0 % 4 == 0) })
    player.setMetronome(gain: 0.5, lead: 1, output: 0)
    player.setLoop(0..<24_000)
    player.seek(to: 0, lead: 48_480)
    player.play()
    let heard = try await render(player, frames: 110_000)
    var starts: [Int] = []
    for (i, value) in heard.enumerated() where abs(value) > 0.01 && i - (starts.last ?? -5_000) > 4_000 {
        starts.append(i)
    }
    // from the first, as there can be silence before the files are being read
    let first = try #require(starts.first)
    // they're quieter with the track, so are noticed a moment later
    #expect(starts.count >= 9 && starts.enumerated().allSatisfy { abs($1 - first - $0 * 12_000) < 8 }, "\(starts)")
    #expect(heard[..<(first + 47_000)].map(abs).max()! > 1.5 * heard[(first + 47_900)...].map(abs).max()!)
    #expect(player.status.underruns == 0)
}
