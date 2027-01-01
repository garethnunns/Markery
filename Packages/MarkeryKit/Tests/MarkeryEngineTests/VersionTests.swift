import Foundation
import Testing

@testable import MarkeryEngine

/// Hits at made-up moments, each with a loudness of its own, so no part is
/// like another.
private func peaks(_ hits: [(at: Double, level: Double)], length: Double) -> Peaks {
    let rate = 750.0
    let count = Int(length * rate)
    var values = [UInt8](repeating: 0, count: count)
    for hit in hits {
        for step in 0..<150 {
            let place = Int((hit.at * rate).rounded()) + step
            guard values.indices.contains(place) else { continue }
            values[place] = max(values[place], UInt8(255 * hit.level * exp(-Double(step) / 40)))
        }
    }
    var data = Data("MKPEAKS2".utf8)
    for number in [length, rate] {
        withUnsafeBytes(of: number.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }
    data.append(1)
    data.append(contentsOf: values)
    data.append(contentsOf: [UInt8](repeating: 0, count: 3 * ((count + 3) / 4)))
    return Peaks(data)!
}

private func hits(_ range: Range<Double>, seed: Int) -> [(at: Double, level: Double)] {
    var numbers = Seeded(seed)
    var at = range.lowerBound
    var all: [(at: Double, level: Double)] = []
    while at < range.upperBound - 0.2 {
        all.append((at, .random(in: 0.3...1, using: &numbers)))
        at += .random(in: 0.1...0.7, using: &numbers)
    }
    return all
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

private func later(_ hits: [(at: Double, level: Double)], by: Double, louder: Double = 1) -> [(
    at: Double, level: Double
)] { hits.map { ($0.at + by, min(1, $0.level * louder)) } }

@Test func theSameAudioIsTheSame() {
    let track = hits(0..<100, seed: 1)
    let old = peaks(track, length: 100)
    #expect(VersionComparison(old: [old], new: [old]).isSame)
    // turned down, and as stems rather than all together
    let quiet = VersionComparison(old: [old], new: [peaks(later(track, by: 0, louder: 0.6), length: 100)])
    #expect(quiet.isSame)
    let (odd, even) = (
        stride(from: 1, to: track.count, by: 2).map { track[$0] },
        stride(from: 0, to: track.count, by: 2).map { track[$0] }
    )
    #expect(VersionComparison(old: [old], new: [peaks(odd, length: 100), peaks(even, length: 100)]).isSame)
    #expect(VersionComparison(old: [old], new: []).pieces.isEmpty)
}

@Test func aLaterStartIsFound() throws {
    let track = hits(0..<100, seed: 2)
    let found = VersionComparison(
        old: [peaks(track, length: 100)], new: [peaks(later(track, by: 1.236), length: 101.3)])
    #expect(found.pieces.count == 1 && found.isMoved, "\(found.pieces)")
    #expect(abs(try #require(found.pieces[0].shift) - 1.236) < 0.004)
    #expect(abs(found.moved(50) - 51.236) < 0.004)
}

@Test func anExtraChorusIsFound() throws {
    let track = hits(0..<120, seed: 3)
    let new = track.filter { $0.at < 60 } + hits(60..<76, seed: 4) + later(track.filter { $0.at >= 60 }, by: 16)
    let found = VersionComparison(old: [peaks(track, length: 120)], new: [peaks(new, length: 136)])
    #expect(found.pieces.map { $0.shift.map { ($0 * 10).rounded() / 10 } } == [0, nil, 16])
    let extra = try #require(found.pieces.dropFirst().first?.range)
    #expect(abs(extra.lowerBound - 60) <= 4 && abs(extra.upperBound - 76) <= 4)
    #expect(abs(found.moved(30) - 30) < 0.004 && abs(found.moved(90) - 106) < 0.004)

    // and one that's been cut
    let back = VersionComparison(old: [peaks(new, length: 136)], new: [peaks(track, length: 120)])
    #expect(back.pieces.first?.shift.map { abs($0) < 0.004 } == true)
    #expect(back.pieces.last?.shift.map { abs($0 + 16) < 0.004 } == true)
    let other = VersionComparison(old: [peaks(track, length: 120)], new: [peaks(hits(0..<120, seed: 9), length: 120)])
    #expect(other.pieces.contains { $0.shift == nil } && !other.isSame)
}
