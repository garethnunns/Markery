import Foundation

/// How often something comes round, such as a snare on each beat.
public struct Pace: Hashable, Sendable {
    /// Each is twice as slow as the one before: 0 is a beat, 1 two beats and -1
    /// half a beat.
    let power: Int
    /// Longer than about nine beats is a break.
    private static let most = 3.2

    public var name: String {
        switch power {
        case 1...: "every \(1 << power) beats"
        case 0: "every beat"
        case -1: "half beats"
        case -2: "quarter beats"
        default: "1/\(1 << -power) beats"
        }
    }

    /// Splits moments, in order, into those at each pace, the one with the most
    /// first. A stray hit or two doesn't make a change of pace. With no grid
    /// it goes by the usual gap between them.
    public static func split(_ times: [Double], on tempo: TempoMap) -> [(pace: Pace, times: [Double])] {
        guard times.count > 1 else { return times.isEmpty ? [] : [(Pace(power: 0), times)] }
        let gaps = zip(times, times.dropFirst()).map { max(1e-3, $1 - $0) }
        let usual = gaps.sorted()[gaps.count / 2]
        let sizes: [Double] = zip(times, gaps).map { time, gap in
            let beat = tempo.bpm(at: time + gap / 2).map { bpm in
                60 / bpm * (tempo.signature(at: time)?.quarters ?? 1)
            }
            return log2(gap / (beat ?? usual))
        }
        // The likeliest pace all the way along: each gap costs how far it is
        // from the pace, and changing costs as much as a few that don't fit.
        let powers = Array(-4...3)
        let change = 3.5
        func cost(_ size: Double, _ power: Int) -> Double {
            // a break says nothing about the pace on either side of it
            size > Self.most ? 0 : min(abs(size - Double(power)), 1)
        }
        var costs = powers.map { cost(sizes[0], $0) }
        var from: [[Int]] = []
        for size in sizes.dropFirst() {
            let best = costs.indices.min { costs[$0] < costs[$1] }!
            let came = costs.indices.map { costs[best] + change < costs[$0] ? best : $0 }
            costs = powers.indices.map { place in
                costs[came[place]] + (came[place] == place ? 0 : change) + cost(size, powers[place])
            }
            from.append(came)
        }
        var place = costs.indices.min { costs[$0] < costs[$1] }!
        var path = [place]
        for came in from.reversed() {
            place = came[place]
            path.append(place)
        }
        path.reverse()
        var found: [Pace: [Double]] = [:]
        for (index, time) in times.enumerated() {
            // Each goes by the gap after it, but for the last before a break.
            let isLast = index == sizes.count || sizes[index] > most
            let gap = isLast && index > 0 ? index - 1 : min(index, sizes.count - 1)
            found[Pace(power: powers[path[gap]]), default: []].append(time)
        }
        return found.map { ($0.key, $0.value) }.sorted {
            ($1.times.count, $0.pace.power) < ($0.times.count, $1.pace.power)
        }
    }
}
