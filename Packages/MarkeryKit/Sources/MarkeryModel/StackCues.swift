import Foundation

/// The cues a hit in a cue stack is: one for it coming on, and one for it going.
public struct StackCue: Equatable, Sendable {
    public var on: Double
    /// Nil if the next hit always takes over from it.
    public var off: Double?
    /// Which hit it's the same as, by the place of the first of them.
    public var first: Int
    /// When this one goes, if nothing takes over first.
    public var goes: Ticks?
}

extension TrackSheet.Lane {
    /// The cues for each of its markers, which are in order of time. They're
    /// counted as they're fired: 1 is the first hit, 2 is it going, and 3 the
    /// next hit. A hit that repeats has the same cues each time round, and so do
    /// those given the same name or number.
    public var stackCues: [StackCue] {
        var made: [StackCue] = []
        var (byNumber, byHit, byName): ([Double: Int], [String: Int], [String: [Int]]) = ([:], [:], [:])
        // Fades in beats aren't quite the same length each time if the tempo
        // drifts, and that isn't worth another cue.
        func near(_ a: Ticks?, _ b: Ticks?) -> Bool {
            let (a, b) = (a?.seconds ?? 0, b?.seconds ?? 0)
            return abs(a - b) <= max(0.02, max(a, b) * 0.15)
        }
        for (place, marker) in markers.enumerated() {
            let number = CueNumber.read(marker.number)
            let fades = marker.fades.over(self.fades)
            let named = byName[marker.name]?.first { first in
                let other = markers[first].fades.over(self.fades)
                return near(fades.fadeIn, other.fadeIn) && near(fades.fadeOut, other.fadeOut)
            }
            let first = (number.map { byNumber[$0] } ?? byHit[marker.hit] ?? named) ?? place
            if first == place {
                if let number {
                    byNumber[number] = place
                } else if !marker.name.isEmpty {
                    byName[marker.name, default: []].append(place)
                }
            }
            if number == nil, !marker.hit.isEmpty { byHit[marker.hit] = first }
            var cue = StackCue(on: 0, first: first)
            if let length = marker.length {
                // it's gone by the end, so it goes before that
                let end = marker.time + max(fades.inside(length).hold, Ticks(seconds: 0.01))
                let next = place + 1 < markers.count ? markers[place + 1].time : nil
                if next.map({ $0 > end + Ticks(seconds: 0.005) }) ?? true { cue.goes = end }
            }
            made.append(cue)
        }

        let going = Set(made.filter { $0.goes != nil }.map(\.first))
        var taken = Set(byNumber.keys)
        var last = 0.0
        for place in made.indices {
            let first = made[place].first
            guard first == place else {
                (made[place].on, made[place].off) = (made[first].on, made[first].off)
                continue
            }
            var on = CueNumber.read(markers[place].number) ?? last.rounded(.down) + 1
            if CueNumber.read(markers[place].number) == nil { while taken.contains(on) { on += 1 } }
            taken.insert(on)
            (made[place].on, last) = (on, on)
            guard going.contains(place) else { continue }
            // the next whole number, or between if somebody has used that
            let next = taken.filter { $0 > on }.min() ?? .infinity
            let gaps = on == on.rounded() ? [1, 0.5, 0.25, 0.1, 0.05, 0.01] : [0.5, 0.25, 0.1, 0.05, 0.01]
            let gap = gaps.first { on + $0 < next - 0.0005 } ?? 0.001
            last = ((on + gap) * 1_000).rounded() / 1_000
            made[place].off = last
            taken.insert(last)
        }
        return made
    }
}
