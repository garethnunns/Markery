import Foundation
import MarkeryModel

/// Sends a track to grandMA3 as a timecode with a track for each lane, through
/// MAson (https://github.com/garethnunns/MAson) running in it.
public struct GrandMA3: Sendable {
    public struct About: Decodable, Equatable, Sendable {
        public var version: String
        public var grandMA3: String
        public var show: String?
        public var allowed: [String: Bool]

        public func allows(_ what: String) -> Bool { allowed[what] == true }
        func isAtLeast(_ other: String) -> Bool { version.compare(other, options: .numeric) != .orderedAscending }
    }

    /// What a lane becomes, by its `styleKey`.
    public enum Style: String, CaseIterable, Sendable {
        /// A cue for each marker, in a sequence for the track and lane.
        case cues
        /// One cue fired by each marker, in a sequence all tracks share: a kick.
        case hits
        /// A cue for each different hit, and one after it that releases what's
        /// in it: a cue stack.
        case stack
        /// The Temp fader of a sequence all tracks share, which goes where the
        /// curve does: that's on while it's up at all, and off at 0.
        case fader
    }

    /// What will be sent for a lane.
    public struct Track: Equatable, Sendable {
        public struct Cue: Equatable, Sendable {
            public var number: Double
            public var name: String
            /// In seconds, if Markery has them. If not, what's there is left.
            public var inFade: Double?
            public var outFade: Double?
            /// Lets go of what the cues before it left on, or nil to leave that
            /// as it is.
            public var releases: Bool?
        }
        public struct Event: Equatable, Sendable {
            public var time: Double
            public var cue: Double?
            /// Where the Temp fader is by then, from 0 to 100, in place of a cue.
            public var level: Double?
        }
        public var lane: String
        public var sequence: String
        /// Its number, if grandMA3 has it already.
        public var number: Int?
        public var newCues: [Cue] = []
        /// Those whose names or fades have changed.
        public var changed: [Cue] = []
        public var events: [Event] = []
        /// The track to use again, if the timecode has it.
        public var key: String?
    }

    /// What sending would do, looked up before it's done.
    public struct Plan: Equatable, Sendable {
        public var show: String?
        public var timecode: String
        /// Its number, if grandMA3 has it already.
        public var number: Int?
        /// How many events there will be replaced.
        public var oldEvents = 0
        public var tracks: [Track] = []
        /// For its marker track.
        public var sections: [TrackSheet.Section] = []
        var change = TimecodeChange()
    }

    struct TimecodeChange: Codable, Equatable, Sendable {
        var no: Int?
        var name: String?
        var offsetSeconds: Double?
        var slot: Int?
        var durationSeconds: Double?
        var frameReadout: String?
    }

    public struct Failure: LocalizedError, Equatable {
        public var errorDescription: String?
        public init(errorDescription: String?) { self.errorDescription = errorDescription }
    }

    private let base: URL
    private let session: URLSession

    /// An address, with a port if it isn't MAson's usual 8089.
    public init(address: String) throws {
        let address = address.trimmingCharacters(in: .whitespaces)
        let whole = address.contains(":") ? address : address + ":8089"
        guard !address.isEmpty, let url = URL(string: "http://\(whole)/api/v1/"), url.host() != nil else {
            throw Failure(errorDescription: "\(address.isEmpty ? "That" : address) isn't an address.")
        }
        base = url
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 15
        session = URLSession(configuration: settings)
    }

    // MARK: Planning

    public func about() async throws -> About { try await get("info") }

    /// Looks up what's there. Things are matched by name, so sending a track
    /// again changes what was sent before. A slot is 1 to 8, or 0 for the
    /// selected one.
    ///
    /// `sections` makes the sections a sequence too, named after the track.
    /// `lyrics` makes them one of their own, with a cue for each line.
    public func plan(
        _ sheet: TrackSheet, sections: Bool, lyrics: Bool = false, styles: [String: Style], slot: Int
    ) async throws -> Plan {
        let name = Self.tidy(sheet.name)
        async let info = about()
        async let timecodes: Timecodes = get("timecodes")
        async let sequences: Sequences = get("sequences")
        let there = try await timecodes.timecodes.first { $0.name == name }
        let about = try await info
        let known = try await sequences.sequences

        var plan = Plan(show: about.show, timecode: name, number: there?.no)
        plan.change = TimecodeChange(
            name: name, offsetSeconds: sheet.start?.seconds ?? 0, slot: slot,
            durationSeconds: sheet.length.seconds, frameReadout: Self.readout(sheet.rate))
        plan.sections = sheet.sections
        for var track in Self.tracks(sheet, sections: sections, lyrics: lyrics, styles: styles) {
            // an older one takes them for events that fire the next cue
            if track.events.contains(where: { $0.level != nil }), !about.isAtLeast("0.10.0") {
                throw Failure(
                    errorDescription: "Curves need a newer version of MAson in grandMA3: 0.10.0 or later.")
            }
            if let sequence = known.first(where: { $0.name == track.sequence }) {
                track.number = sequence.no
                let own: Sequence = try await get("sequences/\(sequence.no)")
                let cues = Dictionary((own.cues ?? []).map { ($0.key, $0) }) { first, _ in first }
                func isOther(_ fade: Double?, _ there: Double?) -> Bool {
                    fade.map { abs($0 - (there ?? 0)) > 0.005 } ?? false
                }
                track.changed = track.newCues.filter { cue in
                    guard let there = cues[Self.key(cue.number)] else { return false }
                    return (there.name ?? "") != cue.name || isOther(cue.inFade, there.inFade)
                        || isOther(cue.outFade, there.outFade)
                        || cue.releases.map { $0 != (there.release ?? false) } ?? false
                }
                track.newCues.removeAll { cues[Self.key($0.number)] != nil }
                let old = there?.tracks?.first { $0.target?.no == sequence.no }
                track.key = old?.key
                plan.oldEvents += old?.eventCount ?? 0
            }
            plan.tracks.append(track)
        }
        return plan
    }

    /// The sections, and the lanes that have a style, with their cues and events.
    static func tracks(
        _ sheet: TrackSheet, sections: Bool, lyrics: Bool = false, styles: [String: Style]
    ) -> [Track] {
        var master: [Track] = []
        if sections, !sheet.sections.isEmpty {
            let own = sheet.sections.map { CueNumber.read($0.number) == nil ? "" : $0.number }
            let markers = zip(sheet.sections, CueNumber.fill(own)).map { section, number in
                var marker = TrackSheet.Marker(number: number, name: section.name, time: section.time)
                marker.fades.fadeIn = section.fadeIn
                return marker
            }
            master = [track(of: .init(name: "Sections", markers: markers), .cues, sequence: tidy(sheet.name))]
        }
        // a curve is only ever a fader, and nothing else is
        let names = Set(sheet.lanes.filter { $0.curve.isEmpty }.map { $0.name.lowercased() })
        let lanes = sheet.lanes.compactMap { lane -> Track? in
            guard !lane.isEmpty, let style = styles[lane.styleKey], lane.curve.isEmpty == (style != .fader) else {
                return nil
            }
            var name = style == .hits || style == .fader ? lane.name : "\(sheet.name) \(lane.name)"
            // markers can be called that too
            if style == .fader, names.contains(name.lowercased()) { name += " Fader" }
            return track(of: lane, style, sequence: tidy(name))
        }
        var sung: [Track] = []
        if lyrics, !sheet.lyrics.isEmpty {
            // a lane can be called that too
            var name = lyricsSequence(of: sheet.name)
            if lanes.contains(where: { $0.sequence.lowercased() == name.lowercased() }) { name += " Sung" }
            let lines = sheet.lyrics.map { TrackSheet.Marker(name: $0.text, time: $0.time) }
            sung = [track(of: .init(name: TrackSheet.lyricsName, markers: lines), .cues, sequence: name)]
        }
        return master + lanes + sung
    }

    static func lyricsSequence(of track: String) -> String { tidy("\(track) \(TrackSheet.lyricsName)") }

    private static func track(of lane: TrackSheet.Lane, _ style: Style, sequence: String) -> Track {
        let markers = lane.markers.sorted { $0.time < $1.time }
        var track = Track(lane: lane.name, sequence: sequence)
        switch style {
        case .hits:
            track.newCues = [cue(1, tidy(lane.name), lane.fades)]
            track.events = markers.map { .init(time: $0.time.seconds, cue: 1) }
        case .cues:
            for (marker, number) in zip(markers, numbers(for: markers.map(\.number))) {
                let own = tidy(marker.name)
                let name = own.isEmpty ? "Cue \(key(number))" : own
                // the same number twice is the same cue, fired again
                if !track.newCues.contains(where: { $0.number == number }) {
                    track.newCues.append(cue(number, name, marker.fades.over(lane.fades)))
                }
                track.events.append(.init(time: marker.time.seconds, cue: number))
            }
        case .stack: stack(markers, of: lane, in: &track)
        case .fader:
            track.newCues = [cue(1, tidy(lane.name), Fades())]
            // grandMA3 goes straight from one level to the next, and stays at
            // the last
            let lines = lane.curve.lines(within: 0.005)
            if let first = lines.first, first.time > 0 {
                track.events.append(.init(time: 0, level: level(first.value)))
            }
            track.events += lines.map { .init(time: $0.time, level: level($0.value)) }
        }
        return track
    }

    /// To the hundredth, as grandMA3 has it.
    private static func level(_ value: Double) -> Double { (value * 10_000).rounded() / 100 }

    /// The cue that turns a hit off is numbered after it: 1.5 for 1.
    private static func stack(_ hits: [TrackSheet.Marker], of lane: TrackSheet.Lane, in track: inout Track) {
        // the same number is the same cue, and so are ones that look the same.
        // Fades in beats aren't quite the same length each time if the tempo
        // drifts, and that isn't worth another cue.
        func near(_ a: Ticks?, _ b: Ticks?) -> Bool {
            let (a, b) = (a?.seconds ?? 0, b?.seconds ?? 0)
            return abs(a - b) <= max(0.02, max(a, b) * 0.15)
        }
        func isSame(_ a: TrackSheet.Marker, _ b: TrackSheet.Marker) -> Bool {
            let (one, other) = (CueNumber.read(a.number), CueNumber.read(b.number))
            if one != nil || other != nil { return one == other }
            let (up, down) = (a.fades.over(lane.fades), b.fades.over(lane.fades))
            return tidy(a.name) == tidy(b.name) && near(up.fadeIn, down.fadeIn) && near(up.fadeOut, down.fadeOut)
        }
        var firsts: [Int] = []
        var kinds: [Int] = []
        for (place, hit) in hits.enumerated() {
            if let kind = firsts.firstIndex(where: { isSame(hits[$0], hit) }) {
                kinds.append(kind)
            } else {
                kinds.append(firsts.count)
                firsts.append(place)
            }
        }
        let numbers = numbers(for: firsts.map { hits[$0].number })
        let taken = numbers.sorted()
        var offs: [Double] = []
        for (first, number) in zip(firsts, numbers) {
            let hit = hits[first]
            let next = taken.first { $0 > number } ?? .infinity
            let gap = [0.5, 0.25, 0.1, 0.05, 0.01].first { number + $0 < next - 0.0005 } ?? 0.001
            let off = ((number + gap) * 1_000).rounded() / 1_000
            offs.append(off)
            let name = [tidy(hit.name), tidy(lane.name)].first { !$0.isEmpty } ?? "Cue \(key(number))"
            let whole = hit.fades.over(lane.fades)
            let fades = hit.length.map { whole.inside($0).fades } ?? whole
            var on = cue(number, name, fades)
            // one straight after another takes over from it
            on.releases = firsts.count > 1 ? true : nil
            track.newCues.append(on)
            // what's released goes over the out fade of the cue that does it
            var out = cue(off, "Off", Fades(fadeOut: fades.fadeOut))
            out.releases = true
            track.newCues.append(out)
        }
        for (place, hit) in hits.enumerated() {
            let kind = kinds[place]
            track.events.append(.init(time: hit.time.seconds, cue: numbers[kind]))
            guard let length = hit.length else { continue }
            // it's gone by the end, so it goes off before that
            let hold = hit.fades.over(lane.fades).inside(length).hold
            let end = hit.time + max(hold, Ticks(seconds: 0.01))
            // still up when the next one comes
            if place + 1 < hits.count, hits[place + 1].time <= end + Ticks(seconds: 0.005) { continue }
            track.events.append(.init(time: end.seconds, cue: offs[kind]))
        }
        track.newCues.sort { $0.number < $1.number }
    }

    private static func cue(_ number: Double, _ name: String, _ fades: Fades) -> Track.Cue {
        // grandMA3 has them to the hundredth
        let seconds = { (fade: Ticks?) in fade.map { ($0.seconds * 100).rounded() / 100 } }
        return .init(number: number, name: name, inFade: seconds(fades.fadeIn), outFade: seconds(fades.fadeOut))
    }

    /// The cue numbers for some markers: their own if they have ones grandMA3
    /// can use, and the next free whole one if not.
    static func numbers(for own: [String]) -> [Double] {
        let known = own.map(CueNumber.read)
        let taken = Set(known.compactMap(\.self))
        var last = 0.0
        return known.map { own in
            var number = own ?? last.rounded(.down) + 1
            if own == nil { while taken.contains(number) { number += 1 } }
            last = max(last, number)
            return number
        }
    }

    private static func readout(_ rate: TimecodeRate?) -> String {
        switch rate {
        case .fps24: "24 fps"
        case .fps30, .fps2997Drop: "30 fps"
        case .fps25, nil: "25 fps"
        }
    }

    /// As grandMA3 keeps a name, or one sent before wouldn't be found again: it
    /// ends at a double quote, and leaves out some of the rest.
    static func tidy(_ name: String) -> String {
        String(name.filter { !"$&*,.;?\\^{|}~".contains($0) }.map { $0 == "\"" ? "'" : $0.isNewline ? " " : $0 })
            .trimmingCharacters(in: .whitespaces)
    }

    /// 5, or 5.25: a number as it's written.
    static func key(_ number: Double) -> String { CueNumber.text(number) }

    // MARK: Sending

    /// Does what a plan says. Cues are added and renamed but never deleted, as
    /// somebody may have programmed them. The events are replaced.
    public func send(_ plan: Plan, progress: @Sendable (Double) async -> Void = { _ in }) async throws {
        let steps = Double(plan.tracks.count + 1)
        let timecode: Int
        if let number = plan.number {
            let _: Numbered = try await send("PATCH", "timecodes/\(number)", plan.change)
            timecode = number
        } else {
            let new: Numbered = try await send("POST", "timecodes", plan.change)
            timecode = new.no
        }
        for (done, track) in plan.tracks.enumerated() {
            await progress(Double(done + 1) / steps)
            let cues = track.newCues.map {
                NewCue(
                    number: $0.number, name: $0.name, inFade: $0.inFade, outFade: $0.outFade, release: $0.releases)
            }
            let sequence: Int
            if let number = track.number {
                sequence = number
                if !cues.isEmpty {
                    let made: Made = try await send("POST", "sequences/\(number)/cues", ["cues": cues])
                    try made.check(cues)
                }
                for cue in track.changed {
                    let made: Sequence.Cue = try await send(
                        "PATCH", "sequences/\(number)/cues/\(Self.key(cue.number))",
                        CueChange(
                            name: cue.name, inFade: cue.inFade, outFade: cue.outFade, release: cue.releases))
                    if cue.releases == true, made.release == nil { throw Self.isOld }
                }
            } else {
                let new: Made = try await send("POST", "sequences", NewSequence(name: track.sequence, cues: cues))
                try new.check(cues)
                sequence = new.no ?? 0
            }
            let key: String
            if let old = track.key {
                let _: Ignored = try await send("DELETE", "timecodes/\(timecode)/tracks/\(old)/events", Nothing?.none)
                key = old
            } else {
                let new: NewTrack = try await send("POST", "timecodes/\(timecode)/tracks", ["sequence": sequence])
                key = new.key
            }
            for start in stride(from: 0, to: track.events.count, by: 500) {
                let some = track.events[start..<min(start + 500, track.events.count)]
                let _: Ignored = try await send(
                    "POST", "timecodes/\(timecode)/tracks/\(key)/events",
                    [
                        "events": some.map {
                            NewEvent(
                                timeSeconds: $0.time, cue: $0.cue, value: $0.level,
                                fader: $0.level == nil ? nil : "temp")
                        }
                    ])
            }
        }
        if !plan.sections.isEmpty {
            // It comes with the first track.
            let now: Timecode = try await get("timecodes/\(timecode)")
            if let markers = now.tracks?.first(where: { $0.target == nil && $0.name == "Marker" }) {
                let path = "timecodes/\(timecode)/tracks/\(markers.key)/events"
                let _: Ignored = try await send("DELETE", path, Nothing?.none)
                let new = plan.sections.map {
                    let length = ($0.end - $0.time).seconds
                    return NewMarker(
                        timeSeconds: $0.time.seconds, name: Self.tidy($0.name),
                        durationSeconds: length > 0 ? length : nil)
                }
                let _: Ignored = try await send("POST", path, ["events": new])
            }
        }
        await progress(1)
    }

    // MARK: Asking

    private struct Timecodes: Decodable { var timecodes: [Timecode] }
    private struct Timecode: Decodable {
        struct Track: Decodable {
            var key: String
            var name: String?
            var eventCount: Int?
            var target: Target?
        }
        struct Target: Decodable { var no: Int? }
        var no: Int
        var name: String?
        var tracks: [Track]?
    }
    private struct Sequences: Decodable { var sequences: [Sequence] }
    private struct Sequence: Decodable {
        struct Cue: Decodable {
            var number: Double?
            var name: String?
            var inFade: Double?
            var outFade: Double?
            /// Not there before MAson 0.9.0.
            var release: Bool?
            var key: String { number.map(GrandMA3.key) ?? "" }
        }
        var no: Int
        var name: String?
        var cues: [Cue]?
    }
    private struct Numbered: Decodable { var no: Int }
    /// A sequence, or cues that were added to one.
    private struct Made: Decodable {
        var no: Int?
        var cues: [Sequence.Cue]?

        /// An older MAson adds a cue without its release, and says nothing.
        func check(_ sent: [NewCue]) throws {
            if sent.contains(where: { $0.release == true }), cues?.contains(where: { $0.release != nil }) != true {
                throw GrandMA3.isOld
            }
        }
    }
    private static let isOld = Failure(
        errorDescription: "Cue stacks need a newer version of MAson in grandMA3: 0.9.0 or later.")
    private struct NewTrack: Decodable { var key: String }
    struct Ignored: Decodable { init(from decoder: Decoder) {} }
    struct Nothing: Encodable {}
    private struct NewCue: Encodable {
        var number: Double
        var name: String
        var inFade: Double?
        var outFade: Double?
        var release: Bool?
    }
    private struct CueChange: Encodable {
        var name: String
        var inFade: Double?
        var outFade: Double?
        var release: Bool?
    }
    private struct NewSequence: Encodable {
        var name: String
        var cues: [NewCue]
    }
    private struct NewEvent: Encodable {
        var timeSeconds: Double
        var cue: Double?
        var value: Double?
        var fader: String?
    }
    private struct NewMarker: Encodable {
        var timeSeconds: Double
        var name: String
        var durationSeconds: Double?
    }
    private struct Problem: Decodable { var error: String? }

    func get<T: Decodable>(_ path: String) async throws -> T { try await send("GET", path, Nothing?.none) }

    func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, _ body: B?) async throws -> T {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure(
                errorDescription:
                    "Nothing answers at \(base.host() ?? ""):\(base.port ?? 0). Is MAson running in grandMA3?")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 405 else {
            throw Failure(errorDescription: "This needs a newer version of MAson in grandMA3: 0.8.0 or later.")
        }
        guard (200..<300).contains(status) else {
            let said = (try? JSONDecoder().decode(Problem.self, from: data))?.error
            throw Failure(errorDescription: said ?? "MAson said no (\(status)).")
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            throw Failure(
                errorDescription: "What's at that address isn't MAson, or it's a version Markery doesn't know.")
        }
    }
}

extension TrackSheet.Lane {
    /// What its style is kept under. A curve can have the same name as a lane
    /// of markers.
    public var styleKey: String { curve.isEmpty ? name : name + " (curve)" }
}
