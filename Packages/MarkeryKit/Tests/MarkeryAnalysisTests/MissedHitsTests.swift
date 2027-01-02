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

@Test func aHitsSoundIsMovedBack() throws {
    let beats = (0..<60).map { 0.5 + Double($0) }
    var (snares, rest) = (Band(length: 62), Band(length: 62))
    for beat in beats { snares.snare(beat) }
    for beat in beats {
        rest.note(57, at: beat - 0.25, for: 0.9)
        rest.hat(beat + 0.5)
    }
    // one is in the wrong stem
    let lost = 44_100 * 30..<44_100 * 31
    let whole = snares.samples
    for place in lost {
        rest.samples[place] += whole[place]
        snares.samples[place] = 0
    }
    func reader(_ samples: [Float]) -> LostSound.Reader {
        { start, count in [(start..<start + count).map { samples.indices.contains($0) ? samples[$0] : 0 }] }
    }
    let sound = try LostSound(of: reader(snares.samples), like: beats.filter { $0 != 30.5 }, rate: 44_100)
    let pieces = try sound.pieces(at: 30.5, until: nil, from: [reader(rest.samples)])
    #expect(pieces.count == 1)
    var off: Float = 0
    for place in lost {
        let at = place - pieces[0].start
        let moved = pieces[0].channels[0].indices.contains(at) ? pieces[0].channels[0][at] : 0
        off += (moved - whole[place]) * (moved - whole[place])
    }
    let all = whole[lost].reduce(0) { $0 + $1 * $1 }
    #expect(off < all / 5, "\(off / all)")
    // where there's nothing to take, nothing is
    let none = try sound.pieces(at: 30.5, until: nil, from: [reader([])])
    #expect(none[0].size == 0)
}
