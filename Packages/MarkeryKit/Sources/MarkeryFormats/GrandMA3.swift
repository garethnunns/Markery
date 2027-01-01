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
        /// One cue fired by each marker, in a sequence all tracks share unless
        /// the track has a short name: a kick.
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
            /// It only lets go of the hit before it.
            var isOff: Bool { releases == true && name == "Off" }
        }
        public struct Event: Equatable, Sendable {
            public var time: Double
            public var cue: Double?
            /// Where the Temp fader is by then, from 0 to 100, in place of a cue.
            public var level: Double?
            /// Starts the sequence from the top, rather than going to the cue.
            public var isTop = false
            /// The marker, section or line it's from, if it's in a project.
            var from = ""
            /// It's the end of a hit, and how long that goes on for after it.
            var isOff = false
            var rest = 0.0
        }
        /// What `source` is for what isn't from a lane.
        static let (sections, lyrics, markers) = ("sections", "lyrics", "markers")
        /// Comes after a marker's id in its repeats.
        static let repeated: Character = "@"

        /// The id of its lane.
        public var source = ""
        public var lane: String
        public var sequence: String
        /// Its number, if grandMA3 has it already.
        public var number: Int?
        /// What it's called there, if that isn't what it would be now.
        var found: String?
        public var cues: [Cue] = []
        /// Those that aren't there yet.
        public var newCues: [Cue] { cues.filter { cue in !there.cues.contains { $0.number == cue.number } } }
        /// What grandMA3 has of it.
        var there = Theirs()
        public var events: [Event] = []
        /// The track to use again, if the timecode has it.
        public var key: String?
        public var style = Style.cues
        /// It's the track's cue list: its sections.
        public var isMain = false
        /// The number a new one gets, if it matters.
        public var newNumber: Int?
        /// Where it goes on the track's page, if it isn't there and there's room.
        public var executor: Int?
    }

    /// The track's page of executors.
    public struct Page: Equatable, Sendable {
        public var number: Int
        public var name: String
        public var isNew: Bool
    }

    /// What sending would do, looked up before it's done.
    public struct Plan: Equatable, Sendable {
        public var show: String?
        public var timecode: String
        /// Its number, if grandMA3 has it already.
        public var number: Int?
        public var tracks: [Track] = []
        /// Sequences the timecode fires that aren't from any of the lanes.
        struct Other: Equatable, Sendable {
            var source: String
            var sequence: String
            var number: Int
            var key: String
            var sheet: TrackSheet
        }
        var others: [Other] = []
        /// What isn't the same in both.
        public var differences: [Difference] = []
        /// What grandMA3 has the track start at, in seconds.
        var startThere: Double?
        /// The timecode's marker track.
        var markersKey: String?
        /// For its marker track.
        public var sections: [TrackSheet.Section] = []
        public var page: Page?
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

    /// Looks up what's there, and what's different. Things are found by what
    /// they were when they were last synced, or else by name. A slot is 1 to 8,
    /// or 0 for the selected one.
    ///
    /// `sections` makes the sections a sequence too, named after the track.
    /// `lyrics` makes them one of their own, with a cue for each line.
    public func plan(
        _ sheet: TrackSheet, sections: Bool, lyrics: Bool = false, styles: [String: Style], slot: Int,
        since synced: Synced? = nil
    ) async throws -> Plan {
        let name = Self.tidy(Self.title(sheet))
        async let info = about()
        async let timecodes: Timecodes = get("timecodes")
        async let sequences: Sequences = get("sequences")
        let all = try await timecodes.timecodes
        let there =
            all.first { synced != nil && $0.no == synced?.timecode && $0.name == synced?.name }
            ?? all.first { $0.name == name }
        let about = try await info
        let known = try await sequences.sequences
        // with no timecode there's nothing it could have been changed from
        let base = there == nil ? nil : synced

        var plan = Plan(show: about.show, timecode: name, number: there?.no)
        plan.change = TimecodeChange(
            name: name, offsetSeconds: sheet.start?.seconds ?? 0, slot: slot,
            durationSeconds: sheet.length.seconds, frameReadout: Self.readout(sheet.rate))
        plan.sections = sheet.sections
        if let start = there?.offsetSeconds, let own = plan.change.offsetSeconds, !Self.isNear(start, own, Self.soon) {
            plan.startThere = start
            plan.differences.append(Self.start(own, start, since: base?.start, rate: sheet.rate))
        }
        var used: Set<Int> = []
        for var track in Self.tracks(sheet, sections: sections, lyrics: lyrics, styles: styles, since: base) {
            // an older one takes them for events that fire the next cue
            if track.events.contains(where: { $0.level != nil }), !about.isAtLeast("0.10.0") {
                throw Failure(
                    errorDescription: "Curves need a newer version of MAson in grandMA3: 0.10.0 or later.")
            }
            var was = base?.track(track.source)
            if let sequence = known.first(where: { was != nil && $0.no == was?.number && $0.name == was?.sequence })
                ?? known.first(where: { $0.name == track.sequence })
            {
                (track.number, track.found) = (sequence.no, sequence.name)
                used.insert(sequence.no)
                let old = there?.tracks?.first { $0.target?.no == sequence.no }
                track.key = old?.key
                if old == nil { was = nil }
                track.there = try await read(sequence.no, old.map { (there!.no, $0.key) })
            } else {
                was = nil
            }
            plan.differences += Self.differences(track, track.there, since: was)
            plan.tracks.append(track)
        }
        if let there { try await others(in: there.no, besides: used, sheet, since: base, &plan) }
        if let first = sheet.desk.sequence { Self.number(&plan.tracks, from: first, around: Set(known.map(\.no))) }
        if let number = sheet.desk.page {
            let pages: Pages = try await get("pages")
            let there = pages.pages.first { $0.no == number }
            plan.page = Page(number: number, name: there?.name ?? name, isNew: there == nil)
            let on: Executors? = there == nil ? nil : try await get("pages/\(number)")
            Self.place(&plan.tracks, among: on?.executors ?? [])
        }
        return plan
    }

    /// A sequence's cues, and the events in a timecode that fire them.
    private func read(_ sequence: Int, _ place: (timecode: Int, key: String)?) async throws -> Theirs {
        let own: Sequence = try await get("sequences/\(sequence)")
        var theirs = Theirs()
        theirs.cues = (own.cues ?? []).compactMap { cue in
            guard let number = cue.number, number > 0 else { return nil }
            let name = cue.name ?? ""
            return .init(
                number: number, name: name.isEmpty ? "Cue \(Self.key(number))" : name, inFade: cue.inFade,
                outFade: cue.outFade, releases: cue.release)
        }
        if let place { theirs.events = try await events(place.timecode, place.key) }
        return theirs
    }

    private func events(_ timecode: Int, _ key: String) async throws -> [Theirs.Event] {
        let all: ReadEvents = try await get("timecodes/\(timecode)/tracks/\(key)/events")
        return all.events.compactMap { event in
            guard let id = event.id, let time = event.timeSeconds else { return nil }
            return .init(
                id: id, time: time, cue: event.cue?.number, level: event.value, name: event.name,
                length: event.durationSeconds)
        }
    }

    /// The marker track, and sequences that the lanes didn't make.
    private func others(
        in number: Int, besides used: Set<Int>, _ sheet: TrackSheet, since base: Synced?, _ plan: inout Plan
    ) async throws {
        let timecode: ReadTimecode = try await get("timecodes/\(number)")
        var own: Set<String> = []
        for style in Style.allCases {
            let styles = Dictionary(sheet.lanes.map { ($0.styleKey, style) }) { first, _ in first }
            own.formUnion(Self.tracks(sheet, sections: true, lyrics: true, styles: styles).map(\.sequence))
        }
        for track in timecode.tracks ?? [] {
            guard let target = track.target else {
                guard track.name == "Marker", plan.markersKey == nil else { continue }
                plan.markersKey = track.key
                plan.differences += Self.differences(
                    sheet.sections, try await events(number, track.key), since: base?.track(Track.markers))
                continue
            }
            guard target.class == "Sequence", let no = target.no, !used.contains(no), (track.eventCount ?? 0) > 0
            else { continue }
            let was = base?.tracks.first { $0.number == no && $0.sequence == target.name }
            // one that has been left out this time is still there, with things in it
            if was != nil {
                let isThere =
                    was!.source == Track.sections
                    ? !sheet.sections.isEmpty
                    : was!.source == Track.lyrics
                        ? !sheet.lyrics.isEmpty : sheet.lanes.contains { $0.id == was!.source && !$0.isEmpty }
                if isThere { continue }
            } else if own.contains(target.name ?? "") {
                continue
            }
            var only = timecode
            only.tracks = [track]
            let fired: ReadEvents = try await get("timecodes/\(number)/tracks/\(track.key)/events")
            let cues: ReadSequence = try await get("sequences/\(no)")
            var read = Self.sheet(only, events: [track.key: fired], sequences: [no: cues])
            read.sections = []
            let short = sheet.desk.short + "_"
            for place in read.lanes.indices where short != "_" && (target.name ?? "").hasPrefix(short) {
                read.lanes[place].name = String(target.name!.dropFirst(short.count)).replacing("_", with: " ")
            }
            guard was != nil || !read.lanes.isEmpty else { continue }
            let source = was?.source ?? "sequence \(no)"
            plan.others.append(
                .init(source: source, sequence: target.name ?? "", number: no, key: track.key, sheet: read))
            let count = track.eventCount ?? 0
            plan.differences.append(
                Difference(
                    id: "\(source) lane", source: source, lane: read.lanes.first?.name ?? target.name ?? "",
                    what: .lane, kind: was == nil ? .new : .deleted, from: was == nil ? .grandMA3 : .markery,
                    title: target.name ?? "Sequence \(no)", markery: nil,
                    grandMA3: "\(count) event\(count == 1 ? "" : "s")",
                    ways: read.lanes.isEmpty ? [.send, .leave] : [.send, .bring, .leave],
                    way: was == nil ? .bring : .send))
        }
    }

    private static func start(_ own: Double, _ there: Double, since was: Double?, rate: TimecodeRate?) -> Difference {
        func text(_ start: Double) -> String {
            let rate = rate ?? .fps25
            return MarkeryModel.Timecode(at: Ticks(seconds: start) + Ticks(rate.ticksPerFrame / 2), rate: rate)
                .description
        }
        let (isOurs, isTheirs) = (was.map { isNear($0, own, soon) }, was.map { isNear($0, there, soon) })
        let who: Difference.From = isTheirs == true ? .markery : isOurs == true ? .grandMA3 : .both
        return Difference(
            id: "start", source: "", lane: "", what: .start, kind: .changed, from: who, title: "Starts at",
            markery: text(own), grandMA3: text(there),
            way: who == .markery ? .send : who == .grandMA3 ? .bring : .leave)
    }

    /// What the track is called there.
    static func title(_ sheet: TrackSheet) -> String { sheet.desk.name.isEmpty ? sheet.name : sheet.desk.name }

    /// The track's cue list and its faders have the first of its numbers, and
    /// the rest start 11 later: one for each executor of a row, and a spare.
    /// Any that are taken are passed over.
    static func number(_ tracks: inout [Track], from first: Int, around taken: Set<Int>) {
        var taken = taken
        for place in tracks.indices where tracks[place].number == nil {
            var number = first + (tracks[place].isMain ? 0 : tracks[place].style == .fader ? 1 : 11)
            while taken.contains(number) { number += 1 }
            taken.insert(number)
            tracks[place].newNumber = number
        }
    }

    /// The same on a page: the cue list on 201 with the faders after it, and
    /// the rest from 101. What's on an executor already stays there.
    static func place(_ tracks: inout [Track], among there: [Executors.Executor]) {
        var taken = Set(there.map(\.no))
        for place in tracks.indices {
            if let number = tracks[place].number, there.contains(where: { $0.object?.no == number }) { continue }
            let isAbove = tracks[place].isMain || tracks[place].style == .fader
            let row = isAbove ? (tracks[place].isMain ? 201...215 : 202...215) : 101...190
            guard let free = row.first(where: { !taken.contains($0) }) else { continue }
            taken.insert(free)
            tracks[place].executor = free
        }
    }

    /// The sections, and the lanes that have a style, with their cues and events.
    static func tracks(
        _ sheet: TrackSheet, sections: Bool, lyrics: Bool = false, styles: [String: Style], since base: Synced? = nil
    ) -> [Track] {
        var master: [Track] = []
        if sections, !sheet.sections.isEmpty {
            let own = sheet.sections.map { CueNumber.read($0.number) == nil ? "" : $0.number }
            let markers = zip(sheet.sections, CueNumber.fill(own)).map { section, number in
                var marker = TrackSheet.Marker(number: number, name: section.name, time: section.time)
                (marker.id, marker.fades.fadeIn) = (section.id, section.fadeIn)
                return marker
            }
            master = [track(of: .init(name: "Sections", markers: markers), .cues, sequence: tidy(title(sheet)))]
            (master[0].isMain, master[0].source) = (true, Track.sections)
        }
        // a curve is only ever a fader, and nothing else is
        let names = Set(sheet.lanes.filter { $0.curve.isEmpty }.map { $0.name.lowercased() })
        let lanes = sheet.lanes.compactMap { lane -> Track? in
            guard !lane.isEmpty, let style = styles[lane.styleKey], lane.curve.isEmpty == (style != .fader) else {
                return nil
            }
            var name =
                sheet.desk.short.isEmpty && (style == .hits || style == .fader)
                ? lane.name : sequence(lane.name, in: sheet)
            // markers can be called that too
            if style == .fader, names.contains(name.lowercased()) { name += " Fader" }
            // a track's own have no spaces, and the lane's name can have
            return track(
                of: numbered(lane, style, since: base?.track(lane.id)), style,
                sequence: tidy(sheet.desk.short.isEmpty ? name : name.replacing(" ", with: "_")))
        }
        var sung: [Track] = []
        if lyrics, !sheet.lyrics.isEmpty {
            // a lane can be called that too
            var name = tidy(sequence(TrackSheet.lyricsName, in: sheet))
            if lanes.contains(where: { $0.sequence.lowercased() == name.lowercased() }) {
                name += sheet.desk.short.isEmpty ? " Sung" : "_Sung"
            }
            let lines = sheet.lyrics.map { line in
                var marker = TrackSheet.Marker(name: line.text, time: line.time)
                marker.id = line.id
                return marker
            }
            let lane = numbered(
                .init(name: TrackSheet.lyricsName, markers: lines), .cues, since: base?.track(Track.lyrics))
            sung = [track(of: lane, .cues, sequence: name)]
            sung[0].source = Track.lyrics
        }
        return master + lanes + sung
    }

    /// What one of the track's own sequences is called.
    private static func sequence(_ name: String, in sheet: TrackSheet) -> String {
        sheet.desk.short.isEmpty ? "\(title(sheet)) \(name)" : "\(sheet.desk.short)_\(name)"
    }

    private static func track(of lane: TrackSheet.Lane, _ style: Style, sequence: String) -> Track {
        let markers = lane.markers.sorted { $0.time < $1.time }
        var track = Track(lane: lane.name, sequence: sequence)
        track.source = lane.id.isEmpty ? lane.styleKey : lane.id
        track.style = style
        switch style {
        case .hits:
            track.cues = [cue(1, tidy(lane.name), lane.fades)]
            track.events = markers.map { .init(time: $0.time.seconds, cue: 1, isTop: true, from: $0.id) }
        case .cues:
            for (marker, number) in zip(markers, numbers(for: markers.map(\.number))) {
                let own = tidy(marker.name)
                let name = own.isEmpty ? "Cue \(key(number))" : own
                // the same number twice is the same cue, fired again
                if !track.cues.contains(where: { $0.number == number }) {
                    track.cues.append(cue(number, name, marker.fades.over(lane.fades)))
                }
                track.events.append(.init(time: marker.time.seconds, cue: number, from: marker.id))
            }
        case .stack: stack(markers, of: lane, in: &track)
        case .fader:
            track.cues = [cue(1, tidy(lane.name), Fades())]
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

    /// A cue for each hit and one for it going, numbered as the lane shows them.
    private static func stack(_ hits: [TrackSheet.Marker], of lane: TrackSheet.Lane, in track: inout Track) {
        var lane = lane
        lane.markers = hits
        let cues = lane.stackCues
        let isOne = cues.allSatisfy { $0.first == 0 }
        for (place, (hit, number)) in zip(hits, cues).enumerated() {
            track.events.append(.init(time: hit.time.seconds, cue: number.on, from: hit.id))
            if let goes = number.goes, let off = number.off {
                let rest = (hit.time + (hit.length ?? Ticks(0)) - goes).seconds
                track.events.append(.init(time: goes.seconds, cue: off, from: hit.id, isOff: true, rest: rest))
            }
            guard number.first == place else { continue }
            let name = [tidy(hit.name), tidy(lane.name)].first { !$0.isEmpty } ?? "Cue \(key(number.on))"
            let whole = hit.fades.over(lane.fades)
            let fades = hit.length.map { whole.inside($0).fades } ?? whole
            var on = cue(number.on, name, fades)
            // one straight after another takes over from it
            on.releases = isOne ? nil : true
            track.cues.append(on)
            guard let off = number.off else { continue }
            // what's released goes over the out fade of the cue that does it
            var out = cue(off, "Off", Fades(fadeOut: fades.fadeOut))
            out.releases = true
            track.cues.append(out)
        }
        track.cues.sort { $0.number < $1.number }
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

    /// Does what's been chosen of a plan, and only that. Cues are added and
    /// changed but never deleted, as somebody may have programmed them.
    public func send(
        _ plan: Plan, _ ways: [String: Difference.Way] = [:], progress: @Sendable (Double) async -> Void = { _ in }
    ) async throws {
        let chosen = Dictionary(
            grouping: plan.differences.filter { Self.way(of: $0, ways) == .send }, by: \.source)
        let steps = Double(plan.tracks.count + 1)
        var change = plan.change
        let timecode: Int
        if let number = plan.number {
            if plan.startThere != nil, chosen[""] == nil { change.offsetSeconds = nil }
            let _: Numbered = try await send("PATCH", "timecodes/\(number)", change)
            timecode = number
        } else {
            let new: Numbered = try await send("POST", "timecodes", change)
            timecode = new.no
        }
        var executors: [Int: Int] = [:]
        for (done, track) in plan.tracks.enumerated() {
            await progress(Double(done + 1) / steps)
            let wanted = chosen[track.source] ?? []
            if let number = track.number, let executor = track.executor { executors[executor] = number }
            guard !wanted.isEmpty else { continue }
            let sequence = try await send(track, wanted, to: timecode)
            if let executor = track.executor { executors[executor] = sequence }
        }
        if let page = plan.page, !executors.isEmpty {
            if page.isNew { try await run("Store Page \(page.number) \"\(page.name)\" /NoConfirm") }
            try await put(executors.mapValues { "Sequence \($0)" }, on: page.number)
            for track in plan.tracks {
                let does: [String: String] =
                    track.style == .hits ? ["Key": "Top"] : track.style == .fader ? ["Fader": "Temp"] : [:]
                guard let executor = track.executor, executors[executor] != nil, !does.isEmpty else { continue }
                let _: Ignored = try await send(
                    "PATCH", "show/DataPools/1/Pages/\(page.number)/\(executor)", ["properties": does])
            }
        }
        for other in plan.others where chosen[other.source]?.contains(where: { $0.what == .lane }) == true {
            let _: Ignored = try await send(
                "DELETE", "timecodes/\(timecode)/tracks/\(other.key)/events", Nothing?.none)
        }
        if !plan.sections.isEmpty, plan.markersKey == nil || chosen[Track.markers] != nil {
            // It comes with the first track.
            let now: Timecode = try await get("timecodes/\(timecode)")
            if let markers = now.tracks?.first(where: { $0.target == nil && $0.name == "Marker" }) {
                let path = "timecodes/\(timecode)/tracks/\(markers.key)/events"
                let _: Ignored = try await send("DELETE", path, Nothing?.none)
                let new = Self.markers(plan.sections).map {
                    NewMarker(timeSeconds: $0.time, name: $0.name ?? "", durationSeconds: $0.length)
                }
                let _: Ignored = try await send("POST", path, ["events": new])
            }
        }
        await progress(1)
    }

    /// Answers with the sequence's number.
    private func send(_ track: Track, _ wanted: [Difference], to timecode: Int) async throws -> Int {
        let isCurve = track.style == .fader
        let adds =
            isCurve ? track.events : wanted.filter { $0.what == .event }.compactMap { $0.ours }.map { track.events[$0] }
        let moves = wanted.filter { [.time, .cue].contains($0.what) }
        // only the cues that something's going to fire
        let fired = Set(adds.compactMap(\.cue) + moves.compactMap { $0.ours.flatMap { track.events[$0].cue } })
        let cues = track.newCues.filter { isCurve || fired.contains($0.number) }.map {
            NewCue(number: $0.number, name: $0.name, inFade: $0.inFade, outFade: $0.outFade, release: $0.releases)
        }
        let sequence: Int
        if let number = track.number {
            sequence = number
            if !cues.isEmpty {
                let made: Made = try await send("POST", "sequences/\(number)/cues", ["cues": cues])
                try made.check(cues)
            }
            try await change(track, wanted, in: number)
        } else {
            let new: Made = try await send(
                "POST", "sequences", NewSequence(no: track.newNumber, name: track.sequence, cues: cues))
            try new.check(cues)
            sequence = new.no ?? 0
        }
        let key: String
        if let old = track.key {
            key = old
        } else {
            let new: NewTrack = try await send("POST", "timecodes/\(timecode)/tracks", ["sequence": sequence])
            key = new.key
        }
        let path = "timecodes/\(timecode)/tracks/\(key)/events"
        if isCurve, track.key != nil { let _: Ignored = try await send("DELETE", path, Nothing?.none) }
        var changes: [String: EventChange] = [:]
        for move in moves {
            guard let ours = move.ours, let theirs = move.theirs else { continue }
            let (event, id) = (track.events[ours], track.there.events[theirs].id)
            if move.what == .time {
                changes[id, default: EventChange()].timeSeconds = event.time
            } else {
                changes[id, default: EventChange()].cue = event.cue
            }
        }
        for (id, change) in changes { let _: Ignored = try await send("PATCH", "\(path)/\(id)", change) }
        // the ones after it move down, so the last goes first
        let gone = wanted.filter { $0.what == .event && $0.ours == nil }
            .compactMap { $0.theirs.map { track.there.events[$0].id } }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        for id in gone { let _: Ignored = try await send("DELETE", "\(path)/\(id)", Nothing?.none) }
        for start in stride(from: 0, to: adds.count, by: 500) {
            let some = adds[start..<min(start + 500, adds.count)]
            let _: Ignored = try await send(
                "POST", path,
                [
                    "events": some.map {
                        NewEvent(
                            timeSeconds: $0.time, cue: $0.cue, value: $0.level, fader: $0.level == nil ? nil : "temp",
                            token: $0.isTop ? "Top" : nil)
                    }
                ])
        }
        return sequence
    }

    /// The names and fades that are wanted, and no more of a cue than that.
    private func change(_ track: Track, _ wanted: [Difference], in sequence: Int) async throws {
        for cue in track.cues {
            guard let there = track.there.cues.first(where: { $0.number == cue.number }) else { continue }
            var change = CueChange()
            for one in wanted {
                switch one.what {
                case .name(cue.number): change.name = cue.name
                case .inFade(cue.number): change.inFade = cue.inFade ?? 0
                case .outFade(cue.number): change.outFade = cue.outFade ?? 0
                default: break
                }
            }
            if let releases = cue.releases, releases != (there.releases ?? false) { change.release = releases }
            guard change != CueChange() else { continue }
            let made: Sequence.Cue = try await send(
                "PATCH", "sequences/\(sequence)/cues/\(Self.key(cue.number))", change)
            if change.release == true, made.release == nil { throw Self.isOld }
        }
    }

    /// Puts things on a page's executors. grandMA3 can say OK to these and leave
    /// some out, until it's asked again.
    func put(_ objects: [Int: String], on page: Int) async throws {
        var left = objects
        for attempt in 0..<8 where !left.isEmpty {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500)) }
            for (executor, object) in left.sorted(by: { $0.key < $1.key }) {
                try await run("Assign \(object) At Page \(page).\(executor)")
            }
            let there: Executors = try await get("pages/\(page)")
            for one in there.executors {
                guard let object = one.object, let kind = object.class, let no = object.no else { continue }
                if left[one.no] == "\(kind) \(no)" { left[one.no] = nil }
            }
        }
        guard left.isEmpty else {
            let which = left.keys.sorted().map { "\(page).\($0)" }.formatted(.list(type: .and))
            throw Failure(errorDescription: "grandMA3 wouldn't put anything on \(which). Try again.")
        }
    }

    func run(_ command: String) async throws {
        struct Answer: Decodable { var result: String? }
        let answer: Answer = try await send("POST", "command", ["command": command])
        guard answer.result == "OK" else {
            throw Failure(errorDescription: "grandMA3 wouldn't do this: \(command)")
        }
    }

    // MARK: Asking

    struct Pages: Decodable {
        struct Page: Decodable {
            var no: Int
            var name: String?
        }
        var pages: [Page]
    }
    struct Executors: Decodable {
        struct Executor: Decodable {
            struct Object: Decodable {
                var `class`: String?
                var no: Int?
                var name: String?
            }
            var no: Int
            var object: Object?
        }
        var executors: [Executor]
    }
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
        var offsetSeconds: Double?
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
    private struct CueChange: Encodable, Equatable {
        var name: String?
        var inFade: Double?
        var outFade: Double?
        var release: Bool?
    }
    private struct NewSequence: Encodable {
        var no: Int?
        var name: String
        var cues: [NewCue]
    }
    private struct NewEvent: Encodable {
        var timeSeconds: Double
        var cue: Double?
        var value: Double?
        var fader: String?
        var token: String?
    }
    private struct EventChange: Encodable {
        var timeSeconds: Double?
        var cue: Double?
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
