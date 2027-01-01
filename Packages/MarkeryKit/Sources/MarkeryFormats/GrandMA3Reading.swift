import Foundation
import MarkeryModel

/// Tracks from grandMA3: a timecode is a track, and each of its tracks that fires
/// a sequence is a lane.
extension GrandMA3 {
    /// A timecode that's there to be read.
    public struct Listed: Identifiable, Equatable, Sendable {
        public var no: Int
        public var name: String
        /// In all its tracks.
        public var events: Int
        public var id: Int { no }
    }

    struct ReadTimecode: Decodable {
        struct Track: Decodable {
            struct Target: Decodable {
                var `class`: String?
                var no: Int?
                var name: String?
            }
            var key: String
            var name: String?
            var eventCount: Int?
            var target: Target?
        }
        var no: Int
        var name: String?
        var offsetSeconds: Double?
        var durationSeconds: Double?
        var frameReadout: String?
        var tracks: [Track]?
    }
    struct ReadEvents: Decodable {
        struct Event: Decodable {
            struct Cue: Decodable {
                var number: Double?
                var name: String?
            }
            var id: String?
            var timeSeconds: Double?
            var token: String?
            var cue: Cue?
            /// Of one that moves a fader: where to, from 0 to 100, and which.
            var value: Double?
            var fader: String?
            /// Of one in the marker track.
            var name: String?
            var durationSeconds: Double?
        }
        var events: [Event]
    }
    struct ReadSequence: Decodable {
        struct Cue: Decodable {
            var number: Double?
            var inFade: Double?
            var outFade: Double?
            var name: String?
            var release: Bool?
        }
        var cues: [Cue]?
    }

    private static let longestLine = Ticks(seconds: 5)

    public func timecodes() async throws -> [Listed] {
        struct All: Decodable { var timecodes: [ReadTimecode] }
        let all: All = try await get("timecodes")
        return all.timecodes.map { timecode in
            Listed(
                no: timecode.no, name: timecode.name ?? "Timecode \(timecode.no)",
                events: (timecode.tracks ?? []).reduce(0) { $0 + ($1.eventCount ?? 0) })
        }
    }

    /// Only looks: nothing in grandMA3 changes.
    public func read(_ no: Int) async throws -> TrackSheet {
        let timecode: ReadTimecode = try await get("timecodes/\(no)")
        var events: [String: ReadEvents] = [:]
        var sequences: [Int: ReadSequence] = [:]
        for track in timecode.tracks ?? [] where (track.eventCount ?? 0) > 0 {
            try Task.checkCancellation()
            events[track.key] = try await get("timecodes/\(no)/tracks/\(track.key)/events")
            if let target = track.target, target.class == "Sequence", let no = target.no, sequences[no] == nil {
                sequences[no] = try await get("sequences/\(no)")
            }
        }
        return Self.sheet(timecode, events: events, sequences: sequences)
    }

    /// What a track's own sequences all start with: the HO of HO_Kick and
    /// HO_Snare. Only in capitals, as Kick_In and Kick_Out don't.
    static func short(of names: [String]) -> String {
        let starts = Set(names.map { String($0.prefix { $0 != "_" }) })
        guard starts.count == 1, let start = starts.first, !start.isEmpty,
            names.allSatisfy({ $0.count > start.count + 1 }),
            start.allSatisfy({ $0.isUppercase || $0.isNumber })
        else { return "" }
        return start
    }

    /// The sequence with the timecode's own name is the track's cue list, so its
    /// cues are the sections. Without one, what's in the marker tracks is. A
    /// sequence of one cue is something that's hit, which says how all of its
    /// markers fade and needs no names.
    static func sheet(
        _ timecode: ReadTimecode, events: [String: ReadEvents], sequences: [Int: ReadSequence]
    ) -> TrackSheet {
        let name = timecode.name ?? "Timecode \(timecode.no)"
        var sheet = TrackSheet(name: name)
        sheet.rate =
            switch timecode.frameReadout {
            case "24 fps": .fps24
            case "25 fps": .fps25
            case "30 fps": .fps30
            default: nil
            }
        sheet.start = timecode.offsetSeconds.map { Ticks(seconds: $0) }
        // one that nobody has set is months
        if let length = timecode.durationSeconds, length < 86_400 { sheet.length = Ticks(seconds: length) }

        let fade = { (seconds: Double?) in seconds.flatMap { $0 > 0 ? Ticks(seconds: $0) : nil } }
        var marked: [TrackSheet.Section] = []
        var others = 0
        // what `tracks` calls theirs, and if there's a lane called that too
        let owned = (timecode.tracks ?? []).compactMap { $0.target?.name }.filter {
            $0.caseInsensitiveCompare(name) != .orderedSame
        }
        sheet.desk.short = short(of: owned)
        let short = sheet.desk.short
        let names =
            short.isEmpty
            ? [" Sung", ""].map { tidy("\(name) \(TrackSheet.lyricsName)") + $0 }
            : ["_Sung", ""].map { "\(short)_\(TrackSheet.lyricsName)" + $0 }
        func lane(_ sequence: String) -> String {
            guard !short.isEmpty, sequence.hasPrefix(short + "_") else { return sequence }
            return String(sequence.dropFirst(short.count + 1)).replacing("_", with: " ")
        }
        let sung = names.first { name in timecode.tracks?.contains { $0.target?.name == name } == true }
        for track in timecode.tracks ?? [] {
            guard let all = events[track.key]?.events.filter({ $0.timeSeconds != nil }), !all.isEmpty else { continue }
            var sorted = all.sorted { $0.timeSeconds! < $1.timeSeconds! }
            guard let target = track.target else {
                marked += sorted.map {
                    let time = Ticks(seconds: $0.timeSeconds!)
                    return .init(name: $0.name ?? "", time: time, end: time + Ticks(seconds: $0.durationSeconds ?? 0))
                }
                continue
            }
            guard target.class == "Sequence", let no = target.no else {
                others += 1
                continue
            }
            let moves = sorted.filter { $0.value != nil && ["temp", "master"].contains($0.fader) }
            sorted.removeAll { $0.value != nil }
            if !moves.isEmpty {
                var curve = TrackSheet.Lane(name: lane(target.name ?? track.name ?? "Sequence \(no)"))
                curve.curve = Curve(
                    moves.map { .init(time: Ticks(seconds: $0.timeSeconds!), value: min(1, max(0, $0.value! / 100))) })
                sheet.lanes.append(curve)
                // what turned it on
                if sorted.count == 1, sorted[0].timeSeconds! <= moves[0].timeSeconds! { continue }
            }
            guard !sorted.isEmpty else { continue }
            let cues = sequences[no]?.cues ?? []
            let isLyrics = target.name == sung
            // those that only turn off what's before them, as `stack` makes
            let offs = Set(cues.dropFirst().filter { $0.release == true && $0.name == "Off" }.compactMap(\.number))
            let isHit = !isLyrics && cues.count(where: { ($0.number ?? 0) > 0 }) - offs.count == 1
            var lane = TrackSheet.Lane(name: lane(target.name ?? track.name ?? "Sequence \(no)"))
            lane.isStack = !offs.isEmpty
            var markers: [TrackSheet.Marker] = []
            for event in sorted {
                let time = Ticks(seconds: event.timeSeconds!)
                // the end of what's on, rather than something of its own
                if event.token == "Off" || event.cue?.number.map(offs.contains) == true {
                    if let last = markers.indices.last, markers[last].length == nil {
                        // a hit goes on until it has faded
                        let off = event.cue?.number.flatMap { number in cues.first { $0.number == number } }
                        let fall = lane.isStack ? fade(off?.outFade) ?? Ticks(0) : Ticks(0)
                        markers[last].length = time - markers[last].time + fall
                    }
                    continue
                }
                var marker = TrackSheet.Marker(name: "", time: time)
                if let number = event.cue?.number, number > 0, !isHit {
                    marker.number = key(number)
                    // what one is called if nobody has said
                    let own = event.cue?.name ?? ""
                    marker.name = own == "Cue \(key(number))" ? "" : own
                    if let cue = cues.first(where: { $0.number == number }) {
                        marker.fades = Fades(fadeIn: fade(cue.inFade), fadeOut: fade(cue.outFade))
                    }
                }
                markers.append(marker)
            }
            guard !markers.isEmpty else { continue }
            if lane.isStack {
                // its name, if nobody gave it one
                let own = " " + tidy(lane.name)
                for place in markers.indices where own.hasSuffix(" " + markers[place].name) { markers[place].name = "" }
            }
            if isHit, let cue = cues.first(where: { ($0.number ?? 0) > 0 }) {
                lane.fades = Fades(fadeIn: fade(cue.inFade), fadeOut: fade(cue.outFade))
            }
            if sheet.sections.isEmpty, !isHit, tidy(lane.name).caseInsensitiveCompare(tidy(name)) == .orderedSame {
                sheet.sections = zip(markers, markers.dropFirst().map(\.time) + [max(sheet.length, markers.last!.time)])
                    .map { marker, end in
                        var section = TrackSheet.Section(
                            number: marker.number, name: marker.name, time: marker.time, end: end)
                        section.fadeIn = marker.fades.fadeIn
                        return section
                    }
                continue
            }
            // which only say when they start
            if isLyrics {
                let ends = markers.dropFirst().map(\.time) + [markers.last!.time + longestLine]
                sheet.lyrics = zip(markers, ends).map {
                    .init($0.name, time: $0.time, end: min($1, $0.time + ($0.length ?? longestLine)))
                }
                continue
            }
            // as Markery names one it sends
            if lane.name.lowercased().hasPrefix(name.lowercased() + " ") {
                lane.name = String(lane.name.dropFirst(name.count + 1))
            }
            lane.markers = markers
            sheet.lanes.append(lane)
        }
        if sheet.sections.isEmpty { sheet.sections = marked.sorted { $0.time < $1.time } }
        if others > 0 {
            sheet.notices.append(
                others == 1
                    ? "A timecode track that doesn't fire a sequence was left out."
                    : "\(others) timecode tracks that don't fire a sequence were left out.")
        }
        return sheet
    }
}
