import Accelerate
import Foundation

/// Works out how two recordings of the same thing go together.
public enum LineUp {
    /// How much later one recording started than another, going by timecode
    /// that's in both, in seconds.
    public static func shift(of runs: [TimecodeRun], against others: [TimecodeRun]) -> Double? {
        var best: (shift: Double, much: Double)?
        for a in others {
            for b in runs where abs(a.fps - b.fps) < 0.1 && a.first.rate == b.first.rate {
                let shift = a.seconds(at: b.first) - b.start
                let much = min(a.end, b.end + shift) - max(a.start, b.start + shift)
                if much > best?.much ?? 1 { best = (shift, much) }
            }
        }
        return best?.shift
    }

    /// The same, going by how loud each is from moment to moment. Nil if they
    /// don't sound like the same thing. Not for the main thread.
    public static func shift(of peaks: [Peaks], against others: [Peaks]) -> Double? {
        let (a, b) = (beats(others, rate), beats(peaks, rate))
        guard min(a.count, b.count) > Int(4 * rate), let found = best(b, in: a) else { return nil }
        // closer, with a minute of each from where they're both going
        let start = max(0, found)
        let both = min(Double(a.count) / rate, found + Double(b.count) / rate) - start
        let from = start + max(0, both / 2 - 30)
        let much = min(60, both)
        let (fineA, fineB) = (level(others, fine, from - 0.1, much + 0.2), level(peaks, fine, from - found, much))
        guard fineB.count > Int(fine) else { return found }
        var closest = (shift: found, alike: -Float.infinity)
        let mean = vDSP.mean(fineB)
        let own = vDSP.add(-mean, fineB)
        for step in 0...(fineA.count - fineB.count) {
            let alike = vDSP.dot(own, Array(fineA[step..<(step + fineB.count)]))
            if alike > closest.alike { closest = (found - 0.1 + Double(step) / fine, alike) }
        }
        return closest.shift
    }

    private static let rate = 50.0
    private static let fine = 500.0

    private static func level(_ peaks: [Peaks], _ rate: Double, _ from: Double, _ length: Double) -> [Float] {
        var sum = [Float](repeating: 0, count: max(0, Int(length * rate)))
        for one in peaks {
            for place in sum.indices {
                let at = from + Double(place) / rate
                let level = one.loudest(from: at, to: at + 1 / rate)
                sum[place] += level * level
            }
        }
        return vForce.sqrt(sum)
    }

    /// Where it gets louder, against how loud it has been: a room and a desk
    /// have the same beats, whatever else is different.
    private static func beats(_ peaks: [Peaks], _ rate: Double) -> [Float] {
        let level = level(peaks, rate, 0, peaks.map(\.length).max() ?? 0)
        guard level.count > 1 else { return [] }
        var usual: Float = 0.01
        var last: Float = 0
        return level.map { now in
            defer { last = now }
            usual += (now - usual) * 0.02
            return min(max(0, now - last) / max(usual, 0.01), 3)
        }
    }

    /// Slides one along all of the other at once, and answers where they're
    /// most alike, if that's plainly better than anywhere else.
    private static func best(_ part: [Float], in whole: [Float]) -> Double? {
        let count = 1 << Int(log2(Double(part.count + whole.count)).rounded(.up))
        guard
            let forward = vDSP.DFT(
                count: count, direction: .forward, transformType: .complexComplex, ofType: Float.self),
            let back = vDSP.DFT(count: count, direction: .inverse, transformType: .complexComplex, ofType: Float.self)
        else { return nil }
        func ready(_ values: [Float]) -> [Float] {
            vDSP.add(-vDSP.mean(values), values) + [Float](repeating: 0, count: count - values.count)
        }
        let none = [Float](repeating: 0, count: count)
        let a = forward.transform(inputReal: ready(whole), inputImaginary: none)
        let b = forward.transform(inputReal: ready(part), inputImaginary: none)
        // a times the conjugate of b
        let real = vDSP.add(vDSP.multiply(a.real, b.real), vDSP.multiply(a.imaginary, b.imaginary))
        let imaginary = vDSP.subtract(vDSP.multiply(a.imaginary, b.real), vDSP.multiply(a.real, b.imaginary))
        let alike = back.transform(inputReal: real, inputImaginary: imaginary).real
        let (place, top) = vDSP.indexOfMaximum(alike)
        let near = Int(rate)
        var next: Float = 0
        for (index, value) in alike.enumerated() {
            let apart = abs(index - Int(place))
            if min(apart, count - apart) > near { next = max(next, value) }
        }
        guard top > 0, top > next * 1.25 else { return nil }
        let shift = Int(place) >= whole.count ? Int(place) - count : Int(place)
        return Double(shift) / rate
    }
}
