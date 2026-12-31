import Foundation
import MarkeryModel
import Testing

private func tempo(_ time: Double, _ bpm: Double, ramps: Bool = false) -> Tempo {
    Tempo(id: "\(time)", time: Ticks(seconds: time), bpm: bpm, ramps: ramps)
}
private func pattern(_ id: String, _ time: Double, _ length: Double, _ end: Double, plays: String? = nil) -> Pattern {
    Pattern(
        id: id, lane: "kick", time: Ticks(seconds: time), length: Ticks(seconds: length), end: Ticks(seconds: end),
        plays: plays)
}
private func close(_ found: [Double], _ wanted: [Double]) -> Bool {
    found.count == wanted.count && zip(found, wanted).allSatisfy { abs($0 - $1) < 0.0001 }
}

@Test func quartersGoThereAndBack() {
    let grid = TempoMap([tempo(1, 120), tempo(5, 60, ramps: true), tempo(9, 180)])
    #expect(abs(grid.quarters(at: 5) - 8) < 1e-9 && abs(grid.quarters(at: 9) - 16) < 1e-9)
    for time in [0, 0.5, 1, 3.2, 5, 6.7, 9, 20.0] {
        #expect(abs(grid.seconds(atQuarter: grid.quarters(at: time)) - time) < 1e-9)
    }
    #expect(TempoMap().quarters(at: 2) == 4 && TempoMap().seconds(atQuarter: 4) == 2)
}

@Test func patternsRepeat() {
    // a bar of 4/4, twice and a half, then a break, then once more
    let patterns = Patterns(
        [pattern("b", 10, 0, 12, plays: "a"), pattern("a", 2, 2, 7), pattern("lost", 0, 0, 9, plays: "gone")],
        TempoMap([tempo(0, 120)]))
    #expect(patterns.all.map(\.id) == ["a", "b"])
    #expect(close(patterns.rounds(of: patterns.all[0]).map(\.seconds), [2, 4, 6]))
    let half = Ticks(seconds: 0.5)
    let hits = patterns.repeats(of: [
        ("1", "kick", Ticks(seconds: 2), half), ("2", "kick", Ticks(seconds: 2.75), half),
        // the next bar's, another lane's, and one before it
        ("3", "kick", Ticks(seconds: 4), half), ("4", "snare", Ticks(seconds: 3), half),
        ("5", "kick", Ticks(seconds: 1), half),
    ])
    #expect(close(hits.map(\.time.seconds), [4, 4.75, 6, 6.75, 10, 10.75]))
    #expect(hits.map(\.marker) == ["1", "2", "1", "2", "1", "2"])
    // cut short where the pattern stops
    #expect(close(hits.compactMap(\.length?.seconds), [0.5, 0.5, 0.5, 0.25, 0.5, 0.5]))
}

@Test func patternsKeepToTheTempo() {
    let grid = TempoMap([tempo(0, 120), tempo(4, 60)])
    let patterns = Patterns([pattern("a", 0, 2, 12)], grid)
    #expect(close(patterns.rounds(of: patterns.all[0]).map(\.seconds), [0, 2, 4, 8]))
    let hits = patterns.repeats(of: [("1", "kick", Ticks(seconds: 0.5), Ticks(seconds: 0.25))])
    #expect(close(hits.map(\.time.seconds), [2.5, 5, 9]))
    #expect(close(hits.compactMap(\.length?.seconds), [0.25, 0.5, 0.5]))
    #expect(abs(patterns.end(of: patterns.all[0], after: 3).seconds - 8) < 0.0001)
}

@Test func aSillyPatternStops() {
    let patterns = Patterns([pattern("a", 0, 0.02, 80_000)], TempoMap())
    #expect(patterns.rounds(of: patterns.all[0]).count == 10_000)
    #expect(patterns.repeats(of: [("1", "kick", Ticks(0), nil)]).count == 9_999)
}
