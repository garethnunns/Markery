import Testing

@testable import MarkeryModel

private func point(_ time: Double, _ value: Double) -> CurvePoint {
    CurvePoint(time: Ticks(seconds: time), value: value)
}

/// Up, over and down again, with handles.
private func hill() -> Curve {
    let (a, b, c) = (point(1, 0), point(2, 1), point(4, 0.25))
    return Curve([
        Curve.smooth(c, from: b, to: nil), Curve.smooth(a, from: nil, to: b), Curve.smooth(b, from: a, to: c),
    ])
}

@Test func aCurveGoesThroughItsPoints() {
    #expect(Curve().value(at: 1) == nil)
    let straight = Curve([point(2, 1), point(1, 0)])
    #expect(straight.value(at: 0) == 0 && straight.value(at: 9) == 1, "it stays where it starts and ends")
    #expect(abs(straight.value(at: 1.5)! - 0.5) < 1e-6 && abs(straight.value(at: 1.25)! - 0.25) < 1e-6)
    let curve = hill()
    #expect(curve.points.map(\.value) == [0, 1, 0.25])
    for point in curve.points { #expect(abs(curve.value(at: point.time.seconds)! - point.value) < 1e-6) }
    // level at the top, and never past it
    #expect(curve.points[1].handleIn!.value == 0 && curve.points[1].handleOut!.value == 0)
    #expect(stride(from: 0, to: 5, by: 0.01).allSatisfy { (0...1).contains(curve.value(at: $0)!) })
}

@Test func handlesCannotTakeItBackInTime() {
    var (a, b) = (point(0, 0), point(1, 1))
    a.handleOut = CurveHandle(time: Ticks(seconds: 5), value: 1)
    b.handleIn = CurveHandle(time: Ticks(seconds: -5), value: -1)
    let piece = Curve.Piece(a, b)
    #expect(abs(piece.x.1 - 1) < 1e-9 && abs(piece.x.2) < 1e-9 && abs(piece.y.1 - 0.2) < 1e-9)
    let values = (0...100).map { piece.value(at: Double($0) / 100) }
    #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 + 1e-6 })
}

@Test func aPointAddedOnACurveLeavesItAsItWas() throws {
    let curve = hill()
    let time = Ticks(seconds: 2.7)
    var (a, b) = (curve.points[1], curve.points[2])
    let split = try #require(Curve.split(a, b, at: time))
    (a.handleOut, b.handleIn) = (split.before, split.after)
    let new = Curve([curve.points[0], a, split.point, b])
    for at in stride(from: 1.0, through: 4, by: 0.05) {
        #expect(abs(new.value(at: at)! - curve.value(at: at)!) < 1e-5, "\(at)")
    }
    #expect(Curve.split(a, b, at: a.time) == nil)
}

@Test func aHandleTurnsTheOther() {
    var bent = hill().points[1]
    let long = bent.handleOut!.time
    bent.bend(CurveHandle(time: Ticks(seconds: -0.5), value: -0.5), isIn: true, alone: false)
    #expect(bent.handleOut!.time == long && abs(bent.handleOut!.value - long.seconds) < 1e-9)
    bent.bend(CurveHandle(time: Ticks(seconds: -0.5), value: 0), isIn: true, alone: true)
    #expect(abs(bent.handleOut!.value - long.seconds) < 1e-9)
}

@Test func aCurveAsStraightLines() {
    let curve = hill()
    let lines = curve.lines(within: 0.01)
    #expect(lines.count > 4 && lines.count < 30)
    #expect(zip(lines, lines.dropFirst()).allSatisfy { $0.time < $1.time })
    let drawn = Curve(lines.map { point($0.time, $0.value) })
    for at in stride(from: 0.5, through: 4.5, by: 0.02) {
        #expect(abs(drawn.value(at: at)! - curve.value(at: at)!) < 0.012)
    }
    #expect(Curve([point(0, 0), point(1, 1)]).lines(within: 0.01).count == 2)
}

@Test func aCurveIsSentAsAValue() throws {
    let osc = try #require(CueMessage("osc /fader/1 {value}"))
    #expect(osc.usesValue && osc.follows)
    #expect(osc.ready(number: nil, name: "", value: 0.5) == .osc(OSC.packet("/fader/1", [.float(50)])))
    #expect(osc.ready(number: "1", name: "") == nil, "it's nothing to a marker")
    let control = try #require(CueMessage("control 2 7 {value}"))
    #expect(control.ready(number: nil, name: "", value: 1) == .control(channel: 1, controller: 7, value: 127))
    #expect(control.ready(number: nil, name: "", value: 0) == .control(channel: 1, controller: 7, value: 0))
    // and these are nothing to a curve
    for text in ["control 1 1 127", "osc /cue/{number} {value}", "osc /go"] {
        #expect(try #require(CueMessage(text)).follows == false)
    }
    #expect(CueMessage("note 1 60 {value}") == nil && CueMessage("program 1 {value}") == nil)
}
