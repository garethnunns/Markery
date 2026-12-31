import Foundation
import MarkeryModel

extension ShowTrack {
    /// A track that could be in a show.
    public struct Known: Sendable {
        public var id: String
        public var name: String
        public var start: Timecode?
        /// In seconds.
        public var length: Double

        public init(id: String, name: String, start: Timecode?, length: Double) {
            (self.id, self.name, self.start, self.length) = (id, name, start, length)
        }
    }

    /// The least there can be of a track for it to have been played, in seconds.
    private static let least = 10.0

    /// Finds the tracks of a show by the timecode that ran for each. Timecode
    /// that's none of theirs could be a track that isn't in the project.
    public static func find(in runs: [TimecodeRun], of tracks: [Known], length: Double) -> [ShowTrack] {
        var found: [(track: ShowTrack, ends: Double)] = []
        var used = [Double](repeating: 0, count: runs.count)
        for track in tracks {
            guard let start = track.start, track.length > 0 else { continue }
            var best: (run: Int, at: Double, much: Double)?
            for (place, run) in runs.enumerated() {
                let at = run.seconds(at: Timecode(at: start.time, rate: run.first.rate))
                let much = min(run.end, at + track.length) - max(run.start, at)
                // one that was started again is where the most of it is
                if much > best?.much ?? 0 { best = (place, at, much) }
            }
            guard let best, best.much >= min(least, track.length / 2) else { continue }
            used[best.run] += best.much
            found.append(
                (
                    ShowTrack(
                        name: track.name, existing: track.id, start: Ticks(seconds: best.at), end: Ticks(0),
                        timecode: start), best.at + track.length
                ))
        }
        let isAnyone = !found.isEmpty
        for (place, run) in runs.enumerated() where used[place] == 0 {
            // a clock that ran through all of it says nothing
            guard run.end - run.start >= 3 * least, runs.count > 1 || run.end - run.start < length * 0.8 else {
                continue
            }
            found.append(
                (
                    ShowTrack(
                        name: "", start: Ticks(seconds: run.start), end: Ticks(0), timecode: run.first, isOn: !isAnyone),
                    run.end
                ))
        }
        found.sort { $0.track.start < $1.track.start }
        return found.indices.map { place in
            var track = found[place].track
            // it's still that track while its timecode runs on
            let run = runs.last { $0.start <= max(track.start.seconds, 0) + 1 && $0.end > track.start.seconds }
            let next = place + 1 < found.count ? found[place + 1].track.start.seconds : length
            track.end = Ticks(seconds: min(next, length, max(found[place].ends, runs.count > 1 ? run?.end ?? 0 : 0)))
            if track.name.isEmpty { track.name = "Track \(place + 1)" }
            return track
        }
    }
}
