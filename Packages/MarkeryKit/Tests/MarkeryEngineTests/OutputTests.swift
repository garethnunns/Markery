import Foundation
import MarkeryEngineCore
import Testing

@testable import MarkeryEngine

/// Plays `value` on all the tracks, and gives what came out of each output.
@MainActor private func play(
    _ bench: Bench, blocks: Int = 40, from: Int64 = 0, value: (Int, Int64) -> Float
) -> [[Float]] {
    mk_set_playing(bench.engine, true)
    var heard = [[Float]](repeating: [], count: bench.outputs)
    for block in 0..<blocks {
        bench.feed(at: from + Int64(block * 512), value: value)
        for (output, samples) in bench.render(512).enumerated() { heard[output] += samples }
    }
    return heard
}

private func tone(_ hertz: Double, _ position: Int64) -> Float {
    Float(0.25 * sin(2 * .pi * hertz * Double(position) / 48_000))
}

/// The size of a tone in the last tenth of a second, in dB against 0.25.
private func size(_ samples: [Float]) -> Double {
    let end = samples.suffix(4_800).map(Double.init)
    let mean = end.reduce(0) { $0 + $1 * $1 } / Double(end.count)
    return 10 * log10(mean * 2) - 20 * log10(0.25)
}

@MainActor @Test func outputsSetToNothingChangeNothing() {
    let (plain, set) = (Bench(outputs: 4), Bench(outputs: 4))
    mk_set_output_band(set.engine, 0, 1, 500, 0, 3)
    mk_set_output_level(set.engine, 0, 1)
    #expect(play(plain) { tone(440, $1) } == play(set) { tone(440, $1) })
}

@MainActor @Test func aDelayIsToTheSample() {
    let bench = Bench(outputs: 4)
    mk_set_output_delay(bench.engine, 0, 1_234)
    mk_set_output_source(bench.engine, 1, 0)
    // more than the fade at the start
    let out = play(bench) { _, at in at == 2_000 ? 0.5 : 0 }
    #expect(out[0].firstIndex { $0 != 0 } == 3_234 && out[0][3_234] == 0.5 && out[1][3_234] == -0.5)
    #expect(out[2].firstIndex { $0 != 0 } == 2_000, "the other pair has it before the delay")

    let longest = Bench()
    mk_set_output_delay(longest.engine, 0, 1_000_000)
    let late = play(longest, blocks: 110) { _, at in at == 2_000 ? 0.5 : 0 }
    #expect(late[0].firstIndex { $0 != 0 } == 50_000, "a second and no more")
}

@MainActor @Test func whatsDelayedIsStillHeardAfterStopping() {
    let bench = Bench()
    mk_set_output_delay(bench.engine, 0, 4_800)
    _ = play(bench, blocks: 4) { _, _ in 0.5 }
    mk_set_playing(bench.engine, false)
    let after = bench.render(9_600)[0]
    #expect(after[3_500] == 0.5 && after.last == 0)
}

@MainActor @Test(arguments: [(0, 100.0, 6.0, 0.7), (1, 400, -9, 2), (2, 2_500, 12, 1), (3, 8_000, -6, 0.7)])
func theEQIsWhatItsCurveSays(band: Int, frequency: Double, gain: Double, q: Double) {
    for hertz in [50.0, 400, 2_500, 12_000] {
        let bench = Bench()
        mk_set_output_band(bench.engine, 0, Int32(band), Float(frequency), Float(gain), Float(q))
        let heard = size(play(bench) { tone(hertz, $1) }[0])
        let said = mk_band_response(48_000, Int32(band), frequency, gain, q, hertz)
        #expect(abs(heard - said) < 0.1, "\(hertz) Hz: \(heard) dB, not \(said)")
    }
    let middle = mk_band_response(48_000, Int32(band), frequency, gain, q, frequency)
    #expect(abs(middle - (band == 1 || band == 2 ? gain : gain / 2)) < 0.01)
    let far = mk_band_response(48_000, Int32(band), frequency, gain, q, band == 0 ? 10 : 23_000)
    if band == 0 || band == 3 { #expect(abs(far - gain) < 0.3) }
}

@MainActor @Test func aShelfCanBeABell() {
    for hertz in [50.0, 100, 2_500] {
        let bench = Bench()
        mk_set_output_band(bench.engine, 0, 0, 100, 6, 1)
        mk_set_output_band_bell(bench.engine, 0, 0, true)
        let said = mk_band_response(48_000, 1, 100, 6, 1, hertz)
        #expect(abs(size(play(bench) { tone(hertz, $1) }[0]) - said) < 0.1, "\(hertz) Hz")
    }
    // and while it plays, without a click
    let bench = Bench()
    mk_set_output_band(bench.engine, 0, 0, 200, 6, 1)
    var heard = play(bench) { tone(200, $1) }[0]
    mk_set_output_band_bell(bench.engine, 0, 0, true)
    heard += play(bench, from: 40 * 512) { tone(200, $1) }[0]
    let steady = zip(heard, heard.dropFirst()).map { abs($0 - $1) }.max()!
    let one = zip(heard, heard.dropFirst()).prefix(40 * 512 - 1).map { abs($0 - $1) }.max()!
    #expect(steady < one * 1.5)
    #expect(abs(size(play(bench, from: 80 * 512) { tone(200, $1) }[0]) - 6) < 0.1, "it gets there")
}

@MainActor @Test func changingAnOutputNeverClicks() {
    let bench = Bench()
    var heard = play(bench) { tone(200, $1) }[0]
    let steady = zip(heard, heard.dropFirst()).map { abs($0 - $1) }.max()!
    let changes: [() -> Void] = [
        { mk_set_output_band(bench.engine, 0, 1, 200, 6, 1) }, { mk_set_output_band(bench.engine, 0, 1, 2_000, 6, 1) },
        { mk_set_output_band(bench.engine, 0, 1, 2_000, 0, 1) }, { mk_set_output_delay(bench.engine, 0, 3_000) },
        { mk_set_output_level(bench.engine, 0, 0) }, { mk_set_output_level(bench.engine, 0, 1) },
        { mk_set_output_delay(bench.engine, 0, 0) },
    ]
    for (index, change) in changes.enumerated() {
        change()
        heard += play(bench, from: Int64((index + 1) * 40 * 512)) { tone(200, $1) }[0]
    }
    let worst = zip(heard, heard.dropFirst()).map { abs($0 - $1) }.max()!
    // twice as loud at most, and two places in it faded across 240 samples
    #expect(worst < steady * 2 + 0.5 / 240 + 1e-4)
    #expect(heard.allSatisfy { $0.isFinite })
    #expect(abs(size(heard)) < 0.01, "as it was, once it's all put back")
}

@MainActor @Test func ltcIsLeftAloneByItsOutputsSetup() {
    let (plain, set) = (Bench(outputs: 6), Bench(outputs: 6))
    for bench in [plain, set] { mk_set_ltc(bench.engine, 3, 1, 0, 0.5) }
    for pair in 0..<3 {
        mk_set_output_level(set.engine, Int32(pair), 0.5)
        mk_set_output_delay(set.engine, Int32(pair), 480)
        mk_set_output_band(set.engine, Int32(pair), 0, 100, 12, 1)
    }
    mk_set_output_source(set.engine, 1, 0)
    mk_set_output_source(set.engine, 2, 1)
    let (before, after) = (play(plain) { _, _ in 0 }, play(set) { _, _ in 0 })
    #expect(before[3].contains { $0 != 0 } && before[3] == after[3])
    #expect(after[4].allSatisfy { $0 == 0 } && after[5].allSatisfy { $0 == 0 }, "a copy of its pair has none")
}

@MainActor @Test func aPairPlaysAnotherAsWellAsItsOwn() {
    let bench = Bench(tracks: 2, outputs: 5)
    mk_set_track_output(bench.engine, 0, 0)
    mk_set_track_output(bench.engine, 1, 2)
    // in a ring, which takes only what's mixed to each
    mk_set_output_source(bench.engine, 0, 1)
    mk_set_output_source(bench.engine, 1, 0)
    mk_set_output_source(bench.engine, 2, 0)
    let out = play(bench) { track, _ in track == 0 ? 0.25 : 0.5 }
    #expect(out.map { $0.last ?? 0 } == [0.75, -0.75, 0.75, -0.75, 0], "the fifth is both sides in mono")
}
