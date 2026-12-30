import Foundation
import MarkeryModel

extension ShowSong {
    /// A song that could be in a show.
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

    /// The least there can be of a song for it to have been played, in seconds.
    private static let least = 10.0

    /// Finds the songs of a show by the timecode that ran for each. Timecode
    /// that's none of theirs could be a song that isn't in the project.
    public static func find(in runs: [TimecodeRun], of songs: [Known], length: Double) -> [ShowSong] {
        var found: [(song: ShowSong, ends: Double)] = []
        var used = [Double](repeating: 0, count: runs.count)
        for song in songs {
            guard let start = song.start, song.length > 0 else { continue }
            var best: (run: Int, at: Double, much: Double)?
            for (place, run) in runs.enumerated() {
                let at = run.seconds(at: Timecode(at: start.time, rate: run.first.rate))
                let much = min(run.end, at + song.length) - max(run.start, at)
                // one that was started again is where the most of it is
                if much > best?.much ?? 0 { best = (place, at, much) }
            }
            guard let best, best.much >= min(least, song.length / 2) else { continue }
            used[best.run] += best.much
            found.append(
                (
                    ShowSong(
                        name: song.name, existing: song.id, start: Ticks(seconds: best.at), end: Ticks(0),
                        timecode: start), best.at + song.length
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
                    ShowSong(
                        name: "", start: Ticks(seconds: run.start), end: Ticks(0), timecode: run.first, isOn: !isAnyone),
                    run.end
                ))
        }
        found.sort { $0.song.start < $1.song.start }
        return found.indices.map { place in
            var song = found[place].song
            // it's still that song while its timecode runs on
            let run = runs.last { $0.start <= max(song.start.seconds, 0) + 1 && $0.end > song.start.seconds }
            let next = place + 1 < found.count ? found[place + 1].song.start.seconds : length
            song.end = Ticks(seconds: min(next, length, max(found[place].ends, runs.count > 1 ? run?.end ?? 0 : 0)))
            if song.name.isEmpty { song.name = "Track \(place + 1)" }
            return song
        }
    }
}
