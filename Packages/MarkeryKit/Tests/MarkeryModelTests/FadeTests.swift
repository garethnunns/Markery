import Testing

@testable import MarkeryModel

private let frame = Ticks(seconds: 0.04)
private func levels(_ markers: (Double, Double, Fades)...) -> Levels {
    Levels(markers.map { (Ticks(seconds: $0.0), Ticks(seconds: $0.1), $0.2) }, least: frame)
}
private func fades(_ up: Double, _ down: Double, isLinear: Bool = false) -> Fades {
    Fades(fadeIn: Ticks(seconds: up), fadeOut: Ticks(seconds: down), isLinear: isLinear)
}
private func places(_ levels: Levels) -> [[Double]] {
    levels.keys.map { [($0.time.seconds * 1000).rounded() / 1000, ($0.level * 1000).rounded() / 1000] }
}

@Test func aLaneComesUpAndGoes() {
    // up over one, there until its length is up, and down over two
    let one = levels((1, 3, fades(1, 2)))
    #expect(places(one) == [[1, 0], [2, 1], [4, 1], [6, 0]])
    #expect(one.keys.map(\.curve) == [.eased, .hold, .eased, .hold])
    #expect(one.level(at: Ticks(0)) == 0 && one.level(at: Ticks(seconds: 1.5)) == 0.5)
    #expect(one.level(at: Ticks(seconds: 1.25)) < 0.2, "it's eased")
    #expect(abs(levels((1, 0, fades(1, 1, isLinear: true))).level(at: Ticks(seconds: 1.25)) - 0.25) < 1e-9)
    // with no fades it's a frame, or its length
    #expect(places(levels((1, 0, Fades()))) == [[0, 0], [1, 1], [1.04, 0]])
    #expect(places(levels((0, 2, Fades()))) == [[0, 1], [2, 0]])
}

@Test func theNextCutsItShort() {
    // hits: each jumps up, from wherever the last had got to
    let hits = levels((1, 0, fades(0, 1)), (1.5, 0, fades(0, 1)))
    #expect(hits.keys.map(\.time.seconds) == [0, 1, 1.46, 1.5, 2.5])
    #expect(hits.keys[2].level > 0.5 && hits.keys[2].curve == .hold)
    #expect(hits.level(at: Ticks(seconds: 1.5)) == 1)
    // and one that fades in carries on from there
    let swell = levels((1, 0, fades(0, 1)), (1.5, 0, fades(1, 1)))
    #expect(places(swell) == [[0, 0], [1, 1], [1.5, 0.5], [2.5, 1], [3.5, 0]])
    // closer than a frame
    let close = levels((1, 0, fades(0, 1)), (1.01, 0, fades(0, 1)), (1.02, 0, Fades()))
    #expect(zip(close.keys, close.keys.dropFirst()).allSatisfy { $0.time < $1.time })
    #expect(close.keys.allSatisfy { (0...1).contains($0.level) } && close.keys.last?.level == 0)
}

@Test func aMarkerHasItsLanesFades() {
    let lane = fades(1, 2, isLinear: true)
    #expect(Fades(fadeOut: Ticks(0)).over(lane) == Fades(fadeIn: Ticks(seconds: 1), fadeOut: Ticks(0), isLinear: true))
    #expect(Fades().over(lane) == lane && Fades(fadeIn: Ticks(0)).isNone && !lane.isNone)
}

@Test func aHitsFadesAreInsideIt() {
    let whole = Fades(fadeIn: Ticks(seconds: 1), fadeOut: Ticks(seconds: 2)).inside(Ticks(seconds: 5))
    #expect(whole.hold == Ticks(seconds: 3) && whole.fades.fadeOut == Ticks(seconds: 2))
    // with no room for both, it comes up first
    let short = Fades(fadeIn: Ticks(seconds: 1), fadeOut: Ticks(seconds: 2)).inside(Ticks(seconds: 1.5))
    #expect(short.hold == Ticks(seconds: 1) && short.fades.fadeOut == Ticks(seconds: 0.5))
    #expect(Fades().inside(Ticks(seconds: 1)).hold == Ticks(seconds: 1))
}
