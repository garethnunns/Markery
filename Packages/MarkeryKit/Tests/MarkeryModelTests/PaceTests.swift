import MarkeryModel
import Testing

@Test func pacesAreSplit() {
    let tempo = TempoMap([Tempo(id: "a", time: Ticks(0), bpm: 120)])
    // four bars on two beats, a break, two bars on each beat, then a roll
    var times = (0..<8).map { Double($0) }
    times += (0..<8).map { 12 + Double($0) / 2 }
    times += (0..<16).map { 16 + Double($0) / 8 }
    let found = Pace.split(times, on: tempo)
    #expect(found.map(\.pace.name) == ["quarter beats", "every beat", "every 2 beats"])
    #expect(found.map(\.times.count) == [16, 8, 8])
    #expect(found[2].times == Array(times[..<8]))
    #expect(found[1].times == Array(times[8..<16]))

    // a stray one isn't a change
    var steady = (0..<16).map { Double($0) / 2 + ($0.isMultiple(of: 2) ? 0.01 : 0) }
    steady.insert(3.25, at: 7)
    #expect(Pace.split(steady, on: tempo).count == 1)
    // with no grid, by the usual gap
    #expect(Pace.split(times, on: TempoMap()).count == 3)
    #expect(Pace.split([], on: tempo).isEmpty)
    #expect(Pace.split([1], on: tempo).first?.times == [1])
}
