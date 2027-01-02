import Testing

@testable import MarkeryAnalysis

/// A song with a snare on the backbeat, and the ones its stem has.
private func song(missing: Range<Double>) throws -> (sound: Sound, has: [Double], lost: [Double]) {
    var band = Band(length: 62)
    let beats = (0..<120).map { 0.5 + Double($0) * 0.5 }
    band.play(beats, chords: [[57, 60, 64], [53, 57, 60]])
    let snares = stride(from: 1, to: 120, by: 2).map { beats[$0] }
    return (band.sound, snares.filter { !missing.contains($0) }, snares.filter(missing.contains))
}

@Test func hitsThatASplitLostAreFound() throws {
    let (sound, has, lost) = try song(missing: 20..<35)
    let all = try MissedHits(in: sound, like: has).all(sensitivity: 0.35).map(\.time)
    #expect(lost.count == 15 && lost.allSatisfy { one in all.contains { abs($0 - one) < 0.005 } })
    // and nothing else but its own: not the kicks, the hats or the chords
    #expect(all.allSatisfy { one in (has + lost).contains { abs($0 - one) < 0.005 } }, "\(all)")
}

@Test func tooFewHitsSayNothing() throws {
    let sound = try song(missing: 0..<0).sound
    #expect(try MissedHits(in: sound, like: [1, 2, 3]).all.isEmpty)
    #expect(try MissedHits(in: Band(length: 0).sound, like: Array(repeating: 1, count: 20)).all.isEmpty)
    #expect(try MissedHits(in: Band(length: 30).sound, like: (1..<20).map(Double.init)).all.isEmpty)
}
