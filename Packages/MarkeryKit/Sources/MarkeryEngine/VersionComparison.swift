import Accelerate
import Foundation

/// Where one version of a track's audio is the same as another, going by how
/// loud each is from moment to moment.
public struct VersionComparison: Equatable, Sendable {
    /// Part of the new version.
    public struct Piece: Equatable, Sendable {
        /// In seconds of the new version.
        public var range: Range<Double>
        /// How much later it is than in the old one, or nil for what isn't in
        /// it.
        public var shift: Double?
    }

    public var pieces: [Piece] = []
    public var isSame: Bool { pieces.allSatisfy { $0.shift.map { abs($0) < 0.002 } ?? false } }
    /// Whether anything that's in both has moved.
    public var isMoved: Bool { pieces.contains { abs($0.shift ?? 0) >= 0.002 } }

    static let rate = 50.0
    private static let fine = 500.0
    private static let block = 200
    /// The most something is looked for either side of where it was.
    private static let reach = 30.0

    public init(pieces: [Piece]) { self.pieces = pieces }

    /// Of all the stems in each, together. Not for the main thread.
    public init(old: [Peaks], new: [Peaks]) {
        let (a, b) = (Self.smooth(Self.mix(old, Self.rate)), Self.smooth(Self.mix(new, Self.rate)))
        guard !a.isEmpty, !b.isEmpty else { return }
        var shifts: [(blocks: Range<Int>, shift: Int?)] = []
        var last = Self.best(b[...], in: a, around: 0, usual: 0, least: 0.3)?.shift ?? 0
        for (place, start) in stride(from: 0, to: b.count, by: Self.block).enumerated() {
            let part = b[start..<min(start + Self.block, b.count)]
            let shift: Int?
            if (part.max() ?? 0) < 0.01 {
                // nothing to go by, so it's wherever the last was, if that's quiet too
                let there = Self.slice(a, start - last, part.count)
                shift = (there.max() ?? 0) < 0.02 ? last : nil
            } else {
                shift = Self.best(part, in: a, around: start, usual: last, least: 0.85)?.shift
            }
            if let shift { last = shift }
            if shifts.last?.shift == shift, !shifts.isEmpty {
                shifts[shifts.count - 1].blocks = shifts.last!.blocks.lowerBound..<(place + 1)
            } else {
                shifts.append((place..<(place + 1), shift))
            }
        }
        // one block on its own that seems to have moved is one that only looks alike
        for place in shifts.indices
        where shifts[place].blocks.count == 1 && shifts.count > 1 && b.count > 4 * Self.block {
            let around = place > 0 ? shifts[place - 1].shift : shifts[place + 1].shift
            if shifts[place].shift != nil, shifts[place].shift != around { shifts[place].shift = nil }
        }
        let (fineA, fineB) = (Self.mix(old, Self.fine), Self.mix(new, Self.fine))
        let length = Double(b.count) / Self.rate
        for (blocks, shift) in shifts {
            let range =
                Double(blocks.lowerBound * Self.block)
                / Self.rate..<min(
                    length, Double(blocks.upperBound * Self.block) / Self.rate)
            let exact = shift.map { Self.refine($0, range, fineA, fineB) }
            if let last = pieces.last, Self.isNear(last.shift, exact) {
                pieces[pieces.count - 1].range = last.range.lowerBound..<range.upperBound
            } else {
                pieces.append(Piece(range: range, shift: exact))
            }
        }
    }

    private static func isNear(_ a: Double?, _ b: Double?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a - b) <= 0.006
    }

    /// Where something in the old version is in the new one. What was in a
    /// part that has gone stays with what came before it.
    public func moved(_ seconds: Double) -> Double {
        let kept = pieces.filter { $0.shift != nil }
        let inside = kept.first {
            let start = $0.range.lowerBound - $0.shift!
            return seconds >= start && seconds < start + $0.range.upperBound - $0.range.lowerBound
        }
        let before = kept.last { $0.range.lowerBound - $0.shift! <= seconds }
        return max(0, seconds + ((inside ?? before ?? kept.first)?.shift ?? 0))
    }

    // MARK: Working it out

    private static func mix(_ peaks: [Peaks], _ rate: Double) -> [Float] {
        let count = Int((peaks.map(\.length).max() ?? 0) * rate)
        guard count > 0 else { return [] }
        var sum = [Float](repeating: 0, count: count)
        for one in peaks {
            for place in 0..<min(count, Int(one.length * rate)) {
                let level = one.loudest(from: Double(place) / rate, to: Double(place + 1) / rate)
                sum[place] += level * level
            }
        }
        return vForce.sqrt(sum)
    }

    /// Something that has moved by half a step would look less like itself.
    private static func smooth(_ levels: [Float]) -> [Float] {
        let weights: [Float] = [1, 2, 3, 2, 1].map { $0 / 9 }
        guard !levels.isEmpty else { return [] }
        return vDSP.convolve([0, 0] + levels + [0, 0], withKernel: weights)
    }

    /// Silence before the start and after the end.
    private static func slice(_ all: [Float], _ start: Int, _ count: Int) -> [Float] {
        (start..<(start + count)).map { all.indices.contains($0) ? all[$0] : 0 }
    }

    /// The shift that makes a part most like the old version, or the usual one
    /// if that's nearly as good: music repeats itself.
    private static func best(
        _ part: ArraySlice<Float>, in old: [Float], around start: Int, usual: Int, least: Float
    ) -> (shift: Int, alike: Float)? {
        let reach = Int(reach * rate)
        let wanted = Array(part)
        let there = slice(old, start - reach, wanted.count + 2 * reach)
        var found: (shift: Int, alike: Float)?
        there.withUnsafeBufferPointer { there in
            let mean = vDSP.mean(wanted)
            let own = vDSP.add(-mean, wanted)
            let power = vDSP.sumOfSquares(own)
            func alike(_ shift: Int) -> Float {
                guard abs(shift) <= reach else { return -1 }
                let other = UnsafeBufferPointer(rebasing: there[(reach - shift)..<(reach - shift + wanted.count)])
                let mean = vDSP.mean(other)
                let otherPower = vDSP.sumOfSquares(other) - mean * mean * Float(wanted.count)
                // both steady, such as a held note
                if power < 1e-3, otherPower < 1e-3 { return abs(mean - vDSP.mean(wanted)) < 0.02 ? 0.9 : 0 }
                return vDSP.dot(own, other) / max((power * otherPower).squareRoot(), 1e-9)
            }
            let same = alike(usual)
            if same > 0.97 {
                found = (usual, same)
                return
            }
            for shift in -reach...reach {
                let value = alike(shift)
                if value > found?.alike ?? -1 { found = (shift, value) }
            }
            if same >= (found?.alike ?? 0) - 0.05 { found = (usual, same) }
        }
        return found.flatMap { $0.alike >= least ? $0 : nil }
    }

    /// To a five hundredth of a second, from up to 20 seconds of it.
    private static func refine(_ shift: Int, _ range: Range<Double>, _ old: [Float], _ new: [Float]) -> Double {
        let start = Int(range.lowerBound * fine)
        let count = min(Int(20 * fine), Int(range.upperBound * fine) - start, new.count - start)
        guard count > 0 else { return Double(shift) / rate }
        let own = slice(new, start, count)
        let middle = Int((Double(shift) / rate * fine).rounded())
        var best = (shift: middle, apart: Float.infinity)
        // the nearest first, so that silence stays where it is
        for step in 0...12 {
            for shift in Set([middle - step, middle + step]).sorted() {
                let apart = vDSP.distanceSquared(own, slice(old, start - shift, count))
                if apart < best.apart * 0.999 { best = (shift, apart) }
            }
        }
        return Double(best.shift) / fine
    }
}
