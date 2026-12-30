import Foundation
import Testing

@testable import MarkeryModel

private func tempo(
    _ id: String, _ seconds: Double, _ bpm: Double, ramps: Bool = false, _ signature: Tempo.Signature? = nil
) -> Tempo { Tempo(id: id, time: Ticks(seconds: seconds), bpm: bpm, ramps: ramps, signature: signature) }

private func near(_ a: [Double], _ b: [Double]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-6 }
}

@Test func aSteadyGrid() throws {
    let map = TempoMap([tempo("a", 1, 120)])
    #expect(near(map.lines(from: 0, to: 2, .beats(1)).map(\.seconds), [0, 0.5, 1, 1.5, 2]))
    #expect(map.lines(from: 0, to: 2, .beats(1)).map(\.isBar) == [false, false, true, false, false])
    #expect(map.place(at: 1)! == (1, 1) && map.place(at: 3.49)! == (2, 1) && map.place(at: 3.5)! == (2, 2))
    // it carries on backwards from the first
    #expect(map.place(at: 0.5)! == (0, 4) && map.place(at: 0)! == (0, 3))
    #expect(try #require(map.nearest(to: 2.2, .beats(4))).seconds == 2.25)
    #expect(TempoMap().lines(from: 0, to: 10, .beats(1)).isEmpty && TempoMap().nearest(to: 1, .bars(1)) == nil)
    // an hour in, it's still exact
    #expect(abs(try #require(map.nearest(to: 3_601.1, .beats(1))).seconds - 3_601) < 1e-9)
}

@Test func beatsCarryOnUntilATimeSignature() {
    // 7/8 after a bar and a half of 4/4, then a new tempo a beat later
    let map = TempoMap([tempo("a", 0, 120, .init(4, 4)), tempo("b", 3, 120, .init(7, 8)), tempo("c", 3.25, 60)])
    #expect(map.place(at: 2.9)! == (2, 2) && map.place(at: 3)! == (3, 1) && map.place(at: 3.25)! == (3, 2))
    let lines = map.lines(from: 2.5, to: 4.75, .beats(1))
    #expect(near(lines.map(\.seconds), [2.5, 3, 3.25, 3.75, 4.25, 4.75]))
    #expect(lines.map(\.isBar) == [false, true, false, false, false, false])
    // six more eighths at 60 end the bar
    #expect(map.place(at: 6.24)! == (3, 7) && map.place(at: 6.25)! == (4, 1))
    // every second bar is the odd ones, whichever tempo they're in
    #expect(map.lines(from: 0, to: 14, .bars(2)).map(\.bar) == [1, 3, 5])
}

@Test func rampsArriveOnTime() {
    // 60 to 120 over 8 seconds is 12 beats
    let map = TempoMap([tempo("a", 0, 60, ramps: true), tempo("b", 8, 120)])
    #expect(map.place(at: 8)! == (4, 1) && map.bpm(at: 4) == 90 && map.bpm(at: 9) == 120)
    let lines = map.lines(from: 0, to: 9, .beats(1)).map(\.seconds)
    #expect(lines.count == 15 && abs(lines[12] - 8) < 1e-9 && abs(lines[13] - 8.5) < 1e-9)
    let gaps = zip(lines.dropFirst(), lines).map { $0 - $1 }
    #expect(zip(gaps.dropFirst(), gaps).allSatisfy { $0 <= $1 + 1e-9 }, "it only gets faster")
    // and slowing down
    let slows = TempoMap([tempo("a", 0, 120, ramps: true), tempo("b", 8, 60)])
    #expect(slows.place(at: 8)! == (4, 1) && slows.lines(from: 0, to: 8, .beats(1)).count == 13)
}

@Test func linesNeverCrowd() {
    let map = TempoMap([tempo("a", 0, 120), tempo("b", 10, 60)])
    #expect(map.step(atLeast: 0.001) == .beats(32) && map.step(atLeast: 0.05) == .beats(8))
    #expect(map.step(atLeast: 0.1) == .beats(4) && map.step(atLeast: 0.4) == .beats(1))
    #expect(map.step(atLeast: 0.6) == .bars(1) && map.step(atLeast: 7) == .bars(4))
}

@Test func whatsOnTheGridCanMoveWithIt() {
    let map = TempoMap([tempo("a", 1, 120), tempo("b", 5, 60, ramps: true), tempo("c", 9, 120)])
    let faster = map.changing(tempo("a", 1, 240), keepsBeats: true)
    #expect(near(faster.points.map(\.time.seconds), [1, 3, 7]))
    #expect(
        near(
            [map.carry(Ticks(seconds: 2), to: faster).seconds, map.carry(Ticks(seconds: 9.5), to: faster).seconds],
            [1.5, 7.5]))
    // part way up the ramp, and before it all starts
    #expect(
        near(
            [map.carry(Ticks(seconds: 6), to: faster).seconds, map.carry(Ticks(seconds: 0.5), to: faster).seconds],
            [4, 0.75]))
    #expect(near(map.changing(tempo("a", 1, 240), keepsBeats: false).points.map(\.time.seconds), [1, 5, 9]))
    #expect(map.isOnBeat(Ticks(seconds: 1.125)) && !map.isOnBeat(Ticks(seconds: 1.06)))
    #expect(map.bpm(moving: 3, to: 2) == 240 && map.bpm(moving: 1, to: 2) == nil && map.bpm(moving: 6, to: 7) == nil)
}

@Test func tappingFindsTheTempo() throws {
    var taps = Taps()
    let late = [0.01, -0.012, 0.004, -0.008, 0.015, -0.003, 0.006, -0.011]
    for i in 0..<8 {
        #expect((taps.tempo == nil) == (i < 4))
        taps.tap(at: 3 + Double(i) * 60 / 128 + late[i])
    }
    let found = try #require(taps.tempo)
    #expect(found.bpm == 128 && abs(found.first - 3) < 0.01)
    // steady enough to be sure it isn't a whole number
    var exact = Taps()
    for i in 0..<16 { exact.tap(at: Double(i) * 60 / 97.4) }
    #expect(exact.tempo?.bpm == 97.4)
    // a gap, or going round a loop, starts again
    taps.tap(at: 20)
    #expect(taps.times == [20])
    taps.tap(at: 19)
    #expect(taps.times == [19])
}

@Test func temposWithoutSenseAreLeftOut() {
    var project = Project()
    func add(_ change: Change) {
        project.apply(
            Edit(
                n: 1, at: Stamp(milliseconds: 1, counter: 0, writer: "w"), by: "p", label: "", undoes: nil,
                set: [change]))
    }
    add(Change(new: .tempo, id: "a").setting(.time, Ticks(0)).setting(.bpm, 0))
    #expect(Tempo(project["a"]!) == nil)
    let kept = tempo("b", 2, 128, ramps: true, .init(6, 8))
    add(kept.setting(Change(new: .tempo, id: "b")))
    #expect(Tempo(project["b"]!) == kept)
    add(Change(new: .tempo, id: "c").setting(.time, Ticks(0)).setting(.bpm, 90).setting(.beats, 0))
    #expect(Tempo(project["c"]!)?.signature == nil)
}

@Test func barsAndBeatsCanBeTyped() {
    let map = TempoMap([Tempo(id: "a", time: Ticks(0), bpm: 120, signature: .init(3, 4))])
    // each bar is a second and a half
    #expect(map.seconds("1") == 0 && map.seconds("3.2") == 3.5 && map.seconds(" 3.2.50 ") == 3.75)
    #expect(map.seconds("3.2.5") == 3.75 && map.seconds("3.2.05").map { abs($0 - 3.525) < 1e-9 } == true)
    for text in ["", "0.1", "3.4", "3.0", "3.", "a", "1.1.1.1", "-2", "3.2.505"] { #expect(map.seconds(text) == nil) }
    for time in [0, 1.25, 7.13] {
        #expect(map.seconds(map.text(at: time)!).map { abs($0 - time) < 0.006 } == true)
    }
    #expect(TempoMap().seconds("1.1") == nil)
}
