import Foundation
import MarkeryModel

/// The project that's open in Reaper, through scripts that Reaper is asked to
/// open and runs. Nothing has to be set up in it.
public enum Reaper {
    /// A marker, or a region if it has an end, in seconds from the start of the
    /// project.
    public struct Mark: Codable, Equatable, Sendable {
        /// Reaper's own, which stays the same when it's changed.
        public var id: String
        public var name: String
        public var time: Double
        public var end: Double?
        public var colour: String?
        /// Its place in the ruler's lanes.
        public var lane: Int
    }

    public struct Lane: Codable, Equatable, Sendable {
        public var name: String
        /// 1 if new regions go in it, 2 if markers do, or 3.
        public var usual: Int
    }

    public struct Open: Codable, Equatable, Sendable {
        /// Empty if it hasn't been saved.
        public var path: String
        /// The timecode at its start, in seconds.
        public var start: Double
        public var length: Double
        public var lanes: [Lane]
        public var marks: [Mark]

        public var name: String {
            path.isEmpty
                ? "a project that hasn't been saved"
                : URL(filePath: path).deletingPathExtension().lastPathComponent
        }
    }

    public struct Failure: LocalizedError, Equatable {
        public var errorDescription: String?
        public init(_ what: String) { errorDescription = what }
    }

    /// Has Reaper run the script that this makes, given where to put its answer.
    public typealias Run = @Sendable (_ script: @Sendable (String) -> String) async throws -> Data

    /// What both had when they were last synced, kept with the track.
    public struct Synced: Codable, Equatable, Sendable {
        public struct Mark: Codable, Equatable, Sendable {
            /// The marker or section it's from.
            public var from: String
            public var id: String
            public var look: Look
            /// What has never been the same in both.
            public var unlike: [Look.Part]?
        }
        /// In seconds since 1970.
        public var at: Double
        public var path: String
        /// Where in the project the track starts, in seconds.
        public var place: Double
        public var marks: [Mark] = []

        public var date: Date { Date(timeIntervalSince1970: at) }

        public init(at: Double, path: String, place: Double) { (self.at, self.path, self.place) = (at, path, place) }
        public init?(text: String?) {
            guard let text, let made = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { return nil }
            self = made
        }
        public var text: String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return String(decoding: (try? encoder.encode(self)) ?? Data(), as: UTF8.self)
        }
    }

    /// What can be different about one, with its time from the track's start.
    public struct Look: Codable, Equatable, Sendable {
        public enum Part: String, Codable, CaseIterable, Sendable { case time, length, name, colour, lane }
        public var time: Double
        public var length: Double?
        public var name: String
        public var colour: String?
        /// The lane's name.
        public var lane: String

        func isSame(_ other: Self, _ part: Part) -> Bool {
            switch part {
            case .time: abs(time - other.time) <= soon
            case .length: (length == nil) == (other.length == nil) && abs((length ?? 0) - (other.length ?? 0)) <= soon
            case .name: name == other.name
            case .colour: colour == other.colour
            case .lane: lane.localizedCaseInsensitiveCompare(other.lane) == .orderedSame
            }
        }
    }

    /// One of the track's markers or sections, as it is in Reaper.
    struct Ours: Equatable, Sendable {
        var id: String
        /// The lane's id, or `sections`.
        var source: String
        var number: Int?
        /// Its number and name, as it is in a project that was exported.
        var label: String
        var laneColour: String?
        var look: Look
        /// It's one of a pattern's repeats, so it's only changed here.
        var isRepeat: Bool { id.contains("@") }
        var isSection: Bool { source == sections }
    }
    struct Theirs: Equatable, Sendable {
        var id: String
        var look: Look
        var isSection: Bool { look.length != nil && look.lane == Reaper.sectionsName }
    }

    public struct Plan: Equatable, Sendable {
        public var open: Open
        /// Where in the project the track starts.
        public var place: Double
        public var differences: [Difference] = []
        var ours: [Ours] = []
        var theirs: [Theirs] = []
        /// Which of theirs each of ours is, by their places.
        var pairs: [Int: Int] = [:]
        public var isEmpty: Bool { ours.isEmpty && theirs.isEmpty }
    }

    public static let sections = "sections"
    static let sectionsName = "Sections"
    static let markersName = "Markers"
    static let soon = 0.002

    // MARK: Comparing

    /// Where in the project the track starts, if nobody has said: where it was
    /// the last time, or else at its timecode.
    public static func place(of sheet: TrackSheet, in open: Open, since synced: Synced?) -> Double {
        if let synced, synced.path == open.path { return synced.place }
        let place = (sheet.start?.seconds ?? 0) - open.start
        return place > 0 && place <= open.length ? place : 0
    }

    /// What's different, and which of them changed it since the last time.
    /// `leaving` are the lanes that aren't synced.
    public static func plan(
        _ sheet: TrackSheet, leaving: Set<String> = [], in open: Open, at place: Double, since synced: Synced?
    ) -> Plan {
        var plan = Plan(open: open, place: place)
        plan.ours = ours(sheet).filter { !leaving.contains($0.source) }
        // another project has none of the same markers
        let known = Set(open.marks.map(\.id))
        let base = synced.flatMap { was in
            was.path == open.path || was.marks.contains { known.contains($0.id) } ? was : nil
        }
        let wasFrom = Dictionary((base?.marks ?? []).map { ($0.from, $0) }) { first, _ in first }
        let wasThere = Dictionary((base?.marks ?? []).map { ($0.id, $0) }) { first, _ in first }

        // those of lanes that are left out aren't new ones
        let out = Set(
            sheet.lanes.filter { leaving.contains($0.id) }.map { $0.name.lowercased() }
                + (leaving.contains(sections) ? [sectionsName.lowercased()] : []))
        let outMarks = Set(ours(sheet).filter { leaving.contains($0.source) }.map(\.id))
        let end = sheet.length > Ticks(0) ? sheet.length.seconds + soon : .infinity
        plan.theirs = open.marks.compactMap { mark in
            let time = mark.time - place
            let was = wasThere[mark.id]
            guard was != nil || time >= -soon && time < end else { return nil }
            if let was, outMarks.contains(was.from) { return nil }
            let name = lane(of: mark, in: open)
            if out.contains(name.lowercased()) { return nil }
            return Theirs(
                id: mark.id,
                look: Look(
                    time: time, length: mark.end.map { $0 - mark.time }, name: tidy(mark.name),
                    colour: mark.colour?.uppercased(), lane: name))
        }

        pair(&plan, wasFrom)
        let places = Dictionary(plan.pairs.map { ($1, $0) }) { first, _ in first }
        for (ours, own) in plan.ours.enumerated() {
            let was = wasFrom[own.id]
            if let theirs = plan.pairs[ours] {
                compare(&plan, ours, theirs, since: was)
                continue
            }
            let isSame = was.map { was in Look.Part.allCases.allSatisfy { was.look.isSame(own.look, $0) } }
            var one = Difference(
                id: own.id, source: own.source, lane: own.look.lane, what: .event,
                kind: was == nil ? .new : .deleted,
                from: was == nil ? .markery : isSame == true ? .there : .both, title: title(own.look, saysTime: true),
                markery: Difference.clock(own.look.time))
            one.ours = ours
            add(one, to: &plan, canBring: was != nil && !own.isRepeat)
        }
        for (theirs, own) in plan.theirs.enumerated() where places[theirs] == nil {
            let was = wasThere[own.id]
            let isSame = was.map { was in
                Look.Part.allCases.allSatisfy {
                    was.look.isSame(own.look, $0) || $0 == .length && own.isSection
                        || $0 == .colour && own.look.colour == nil
                }
            }
            var one = Difference(
                id: "reaper \(own.id)", source: source(own, sheet), lane: own.look.lane, what: .event,
                kind: was == nil ? .new : .deleted,
                from: was == nil ? .there : isSame == true ? .markery : .both, title: title(own.look, saysTime: true),
                there: Difference.clock(own.look.time))
            one.theirs = theirs
            add(one, to: &plan, canBring: own.look.time >= -soon)
        }
        return plan
    }

    static func ours(_ sheet: TrackSheet) -> [Ours] {
        func number(_ text: String) -> Int? { Int(text).flatMap { $0 > 0 ? $0 : nil } }
        return sheet.sections.map { section in
            Ours(
                id: section.id, source: sections, number: number(section.number), label: tidy(section.label),
                look: Look(
                    time: section.time.seconds, length: (section.end - section.time).seconds,
                    name: tidy(section.name), colour: section.colour?.uppercased(), lane: sectionsName))
        }
            + sheet.lanes.flatMap { lane in
                lane.markers.map { marker in
                    Ours(
                        id: marker.id, source: lane.id, number: number(marker.number), label: tidy(marker.label),
                        laneColour: lane.colour,
                        look: Look(
                            time: marker.time.seconds,
                            length: marker.length.flatMap { $0 > Ticks(0) ? $0.seconds : nil },
                            name: tidy(marker.name), colour: (marker.colour ?? lane.colour)?.uppercased(),
                            lane: lane.name))
                }
            }
    }

    private static func tidy(_ name: String) -> String {
        name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The lane that it's in, or what it is if that has no name.
    private static func lane(of mark: Mark, in open: Open) -> String {
        let name = open.lanes.indices.contains(mark.lane) ? open.lanes[mark.lane].name : ""
        if mark.end != nil, name.isEmpty || name.lowercased().hasPrefix("section") { return sectionsName }
        return name.isEmpty ? markersName : name
    }

    private static func source(_ theirs: Theirs, _ sheet: TrackSheet) -> String {
        if theirs.isSection { return sections }
        let name = theirs.look.lane
        return sheet.lanes.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame && $0.curve.isEmpty }?
            .id ?? "lane \(name.lowercased())"
    }

    /// Its name, or when it is, unless what it's shown with says that.
    private static func title(_ look: Look, saysTime: Bool) -> String {
        !look.name.isEmpty ? look.name : saysTime ? "Marker" : "Marker at \(Difference.clock(look.time))"
    }

    private static func add(_ one: Difference, to plan: inout Plan, canBring: Bool) {
        var one = one
        one.ways = canBring ? [.send, .bring, .leave] : [.send, .leave]
        one.way = one.from == .markery ? .send : one.from == .there && canBring ? .bring : .leave
        plan.differences.append(one)
    }

    /// Finds which are the same ones: those that were, then those at the same
    /// time, then those with a name that only they have.
    private static func pair(_ plan: inout Plan, _ was: [String: Synced.Mark]) {
        var left = Set(plan.theirs.indices)
        func pair(_ ours: Int, _ theirs: Int) {
            plan.pairs[ours] = theirs
            left.remove(theirs)
        }
        let byID = Dictionary(plan.theirs.enumerated().map { ($1.id, $0) }) { first, _ in first }
        for (place, own) in plan.ours.enumerated() {
            if let theirs = was[own.id].flatMap({ byID[$0.id] }), left.contains(theirs) { pair(place, theirs) }
        }
        // by the hundredth, looking at those either side too
        func key(_ time: Double) -> Int { Int((time * 100).rounded()) }
        var byTime = Dictionary(grouping: left) { key(plan.theirs[$0].look.time) }
        for hasLane in [true, false] {
            for hasName in [true, false] where hasLane || hasName {
                for (place, own) in plan.ours.enumerated() where plan.pairs[place] == nil {
                    let near = (-1...1).flatMap { byTime[key(own.look.time) + $0] ?? [] }.sorted()
                    let found = near.first { other in
                        let look = plan.theirs[other].look
                        return left.contains(other) && own.look.isSame(look, .time)
                            && (!hasLane || own.look.isSame(look, .lane))
                            && (!hasName || look.name == own.look.name || look.name == own.label)
                            && own.isSection == plan.theirs[other].isSection
                    }
                    if let found { pair(place, found) }
                }
            }
        }
        byTime = [:]
        func only<S: Sequence>(_ places: S, _ look: (Int) -> Look) -> [String: Int] where S.Element == Int {
            Dictionary(grouping: places.filter { !look($0).name.isEmpty }) {
                "\(look($0).lane.lowercased())\n\(look($0).name)"
            }.compactMapValues { $0.count == 1 ? $0[0] : nil }
        }
        let alone = only(plan.ours.indices.filter { plan.pairs[$0] == nil && was[plan.ours[$0].id] == nil }) {
            plan.ours[$0].look
        }
        let others = only(left) { plan.theirs[$0].look }
        for (name, place) in alone { if let other = others[name] { pair(place, other) } }
    }

    private static func compare(_ plan: inout Plan, _ ours: Int, _ theirs: Int, since was: Synced.Mark?) {
        let (own, there) = (plan.ours[ours], plan.theirs[theirs])
        for part in Look.Part.allCases where !own.look.isSame(there.look, part) {
            let isKnown = was.map { $0.unlike?.contains(part) != true } ?? false
            let isOurs = isKnown ? was!.look.isSame(own.look, part) : nil
            let isTheirs = isKnown ? was!.look.isSame(there.look, part) : nil
            let what: Difference.What
            let (here, other): (String, String)
            var canBring = !own.isRepeat
            switch part {
            case .time:
                what = .time
                (here, other) = (Difference.clock(own.look.time), Difference.clock(there.look.time))
                canBring = canBring && there.look.time >= -soon
            case .length:
                // a section goes on until the next, so all that counts is
                // whether it's different from how it was sent
                if own.isSection, there.look.length != nil, isOurs != false { continue }
                what = .length
                func text(_ length: Double?) -> String { length.map(Difference.clock) ?? "None" }
                (here, other) = (text(own.look.length), text(there.look.length))
                canBring = canBring && !own.isSection
            case .name:
                // with its number in front, as it was exported
                if !isKnown, there.look.name == own.label { continue }
                what = .text
                func text(_ name: String) -> String { name.isEmpty ? "No name" : name }
                (here, other) = (text(own.look.name), text(there.look.name))
            case .colour:
                // Reaper's usual one isn't anybody's choice
                if there.look.colour == nil { continue }
                what = .colour
                (here, other) = (own.look.colour ?? "None", there.look.colour ?? "None")
            case .lane:
                what = .home
                (here, other) = (own.look.lane, there.look.lane)
                canBring = canBring && !own.isSection && !there.isSection
            }
            let from: Difference.From =
                switch (isOurs, isTheirs) {
                case (false, true): .markery
                case (true, false): .there
                default: .both
                }
            var one = Difference(
                id: "\(own.id) \(part.rawValue)", source: own.source, lane: own.look.lane, what: what, kind: .changed,
                from: from, title: title(own.look, saysTime: part == .time), markery: here, there: other)
            (one.ours, one.theirs) = (ours, theirs)
            add(one, to: &plan, canBring: canBring)
        }
    }

    // MARK: Keeping

    /// What they both have now. What's still different is left as it was, so
    /// next time it's known who changed it.
    public static func synced(_ plan: Plan, since base: Synced?, at date: Date) -> Synced {
        var now = Synced(at: date.timeIntervalSince1970, path: plan.open.path, place: plan.place)
        let was = Dictionary((base?.marks ?? []).map { ($0.from, $0) }) { first, _ in first }
        var left: [Int: Set<Look.Part>] = [:]
        for one in plan.differences {
            guard let ours = one.ours, one.theirs != nil else { continue }
            let part: Look.Part? =
                switch one.what {
                case .time: .time
                case .length: .length
                case .text: .name
                case .colour: .colour
                case .home: .lane
                default: nil
                }
            if let part { left[ours, default: []].insert(part) }
        }
        for (ours, theirs) in plan.pairs.sorted(by: { $0.key < $1.key }) {
            let own = plan.ours[ours]
            var made = Synced.Mark(from: own.id, id: plan.theirs[theirs].id, look: own.look)
            var unlike: [Look.Part] = []
            for part in Look.Part.allCases where left[ours]?.contains(part) == true {
                guard let old = was[own.id], old.unlike?.contains(part) != true else {
                    unlike.append(part)
                    continue
                }
                switch part {
                case .time: made.look.time = old.look.time
                case .length: made.look.length = old.look.length
                case .name: made.look.name = old.look.name
                case .colour: made.look.colour = old.look.colour
                case .lane: made.look.lane = old.look.lane
                }
            }
            if !unlike.isEmpty { made.unlike = unlike }
            now.marks.append(made)
        }
        // one that's gone from either and was left, and lanes that are left out
        // this time but may not be the next
        let (from, ids) = (Set(now.marks.map(\.from)), Set(now.marks.map(\.id)))
        let there = Set(plan.open.marks.map(\.id))
        let (ours, out) = (Set(plan.ours.map(\.id)), there.subtracting(plan.theirs.map(\.id)))
        now.marks += (base?.marks ?? []).filter {
            !from.contains($0.from) && !ids.contains($0.id)
                && (ours.contains($0.from) || there.contains($0.id) || out.contains($0.id))
        }
        return now
    }

    // MARK: Bringing

    /// The changes that bring what's chosen into the project.
    public static func bring(
        _ plan: Plan, _ ways: [String: Difference.Way], into track: String, in project: Project
    ) -> [Change] {
        let wanted = plan.differences.filter { $0.way(in: ways) == .bring }
        var new = TrackSheet(name: "Reaper")
        var sets: [String: Change] = [:]
        var order: [String] = []
        func set(_ id: String, _ change: (Change) -> Change) {
            if sets[id] == nil { order.append(id) }
            sets[id] = change(sets[id] ?? Change(id))
        }
        var removed: [Change] = []
        let colours = project.laneColours
        let lanes = project.all(.lane).sorted(by: .order).filter { $0[.holds] != .curve }
        func lane(_ name: String) -> Item? {
            lanes.first { ($0[.name] ?? "").localizedCaseInsensitiveCompare(name) == .orderedSame }
        }
        /// Nothing if it's the lane's.
        func colour(_ look: Look, in lane: Item?) -> String? {
            look.colour == lane.flatMap({ colours[$0.id] })?.uppercased() ? nil : look.colour
        }
        func length(_ look: Look) -> Ticks? { look.length.map { Ticks(seconds: $0) } }
        /// What's moving to a lane that isn't there yet goes in with the new ones.
        func add(_ marker: TrackSheet.Marker, to name: String) {
            if let place = new.lanes.firstIndex(where: {
                $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
            }) {
                new.lanes[place].markers.append(marker)
            } else {
                new.lanes.append(.init(name: name, markers: [marker]))
            }
        }

        for one in wanted {
            guard let theirs = one.theirs else {
                if let ours = one.ours { removed.append(.remove(plan.ours[ours].id)) }
                continue
            }
            let there = plan.theirs[theirs]
            let time = Ticks(seconds: max(0, there.look.time))
            guard let ours = one.ours else {
                if there.isSection {
                    new.sections.append(
                        .init(name: there.look.name, colour: there.look.colour, time: time, end: time))
                } else {
                    let home = lane(there.look.lane)
                    add(
                        .init(
                            name: there.look.name, colour: colour(there.look, in: home), time: time,
                            length: length(there.look)),
                        to: there.look.lane)
                }
                continue
            }
            let id = plan.ours[ours].id
            switch one.what {
            case .time: set(id) { $0.setting(.time, time) }
            case .length: set(id) { $0.setting(.length, length(there.look)) }
            case .text:
                let isSection = plan.ours[ours].isSection
                set(id) { $0.setting(.name, there.look.name.isEmpty && !isSection ? nil : there.look.name) }
            case .colour:
                let own = plan.ours[ours].isSection ? nil : project[id]?[.lane].flatMap { project[$0] }
                set(id) { $0.setting(.colour, colour(there.look, in: own)) }
            case .home:
                if let home = lane(there.look.lane) { set(id) { $0.setting(.lane, home.id) } }
            default: break
            }
        }
        new.sections.sort { $0.time < $1.time }
        for place in new.lanes.indices { new.lanes[place].markers.sort { $0.time < $1.time } }
        var names: [String: String] = [:]
        return order.compactMap { sets[$0] } + removed
            + new.changes(for: track, in: project, taking: [.markers, .sections], replacing: false, lanes: &names)
    }

    // MARK: Scripts

    /// What's in the project that's open.
    public static func read(_ run: Run) async throws -> Open {
        try answer(await run { script("", answering: $0) })
    }

    /// All of the project that's open, as a track: its audio, tempo and markers.
    /// Reaper saves a copy beside the answer, and its own file isn't touched.
    public static func whole(_ run: Run) async throws -> TrackSheet {
        let data = try await run { path in
            """
            -- Made by Markery, to import the project that's open.
            local r = reaper
            local out = \(quoted(path))
            local _, path = r.EnumProjects(-1)
            r.Main_SaveProjectEx(0, out .. ".rpp", 0)
            local file = io.open(out .. ".rpp", "rb")
            local all = file and file:read("a") or ""
            if file then file:close() end
            file = io.open(out .. ".part", "wb")
            if file then
              file:write(path, "\\n", all)
              file:close()
              os.rename(out .. ".part", out)
            end
            """
        }
        let parts = String(decoding: data, as: UTF8.self).split(
            separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts[0])
        guard parts.count == 2, !parts[1].isEmpty else { throw Failure("Reaper couldn't save a copy of its project.") }
        // one that has never been saved has no files beside it
        return try TrackSheet(reaper: String(parts[1]), at: URL(filePath: path.isEmpty ? "/From Reaper.rpp" : path))
    }

    /// Changes what's chosen in Reaper, as one step to undo there, and answers
    /// with what it has then.
    public static func send(_ plan: Plan, _ ways: [String: Difference.Way], _ run: Run) async throws -> Open {
        let changes = lines(plan, ways)
        guard !changes.isEmpty else { return plan.open }
        let all = """
            local _, now = r.EnumProjects(-1)
            if now ~= \(quoted(plan.open.path)) then error("another", 0) end
            r.Undo_BeginBlock2(0)
            r.PreventUIRefresh(1)
            local ok, why = pcall(function()
            \(changes.joined(separator: "\n"))
            end)
            r.PreventUIRefresh(-1)
            r.UpdateTimeline()
            r.Undo_EndBlock2(0, "Sync with Markery", -1)
            if not ok then error(why, 0) end
            """
        return try answer(await run { script(all, answering: $0) })
    }

    /// What to do about each that's being sent.
    static func lines(_ plan: Plan, _ ways: [String: Difference.Way]) -> [String] {
        var lanes = plan.open.lanes
        var made: [String] = []
        var marks: [String] = []
        func lane(_ name: String, _ colour: String?) -> Int {
            if let place = lanes.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                return place
            }
            // where new ones go, if that hasn't a name
            let usual = name == sectionsName ? 1 : name == markersName ? 2 : 0
            if usual > 0, let place = lanes.firstIndex(where: { $0.name.isEmpty && $0.usual & usual != 0 }) {
                return place
            }
            lanes.append(.init(name: name, usual: 0))
            made.append("lane(\(lanes.count - 1), \(quoted(name)), \(native(colour)))")
            return lanes.count - 1
        }
        func number(_ value: Double) -> String { String(format: "%.12f", value) }
        func add(_ own: Ours) {
            let start = plan.place + own.look.time
            let end = own.look.length.map { start + $0 } ?? start
            marks.append(
                "add(\(own.look.length != nil), \(number(start)), \(number(end)), \(quoted(own.look.name)), \(own.number ?? -1), \(native(own.look.colour)), \(lane(own.look.lane, own.laneColour)))"
            )
        }
        let wanted = plan.differences.filter { $0.way(in: ways) == .send }
        var changed: [Int: (ours: Int, whats: Set<Difference.What>)] = [:]
        for one in wanted {
            switch (one.ours, one.theirs) {
            case (let ours?, nil): add(plan.ours[ours])
            case (nil, let theirs?): marks.append("remove(\(quoted(plan.theirs[theirs].id)))")
            case (let ours?, let theirs?): changed[theirs, default: (ours, [])].whats.insert(one.what)
            default: break
            }
        }
        for (theirs, change) in changed.sorted(by: { $0.key < $1.key }) {
            let (there, own) = (plan.theirs[theirs], plan.ours[change.ours])
            let (whats, id) = (change.whats, quoted(there.id))
            if (there.look.length == nil) != (own.look.length == nil), whats.contains(.length) {
                // a marker can't be made a region
                marks.append("remove(\(id))")
                add(own)
                continue
            }
            if !whats.isDisjoint(with: [.time, .length]) {
                let start = plan.place + (whats.contains(.time) ? own.look.time : there.look.time)
                let length = whats.contains(.length) ? own.look.length : there.look.length
                marks.append("move(\(id), \(number(start)), \(number(start + (length ?? 0))))")
            }
            if whats.contains(.text) { marks.append("name(\(id), \(quoted(own.look.name)))") }
            if whats.contains(.colour) { marks.append("set(\(id), \"I_CUSTOMCOLOR\", \(native(own.look.colour)))") }
            if whats.contains(.home) {
                marks.append("set(\(id), \"I_LANENUMBER\", \(lane(own.look.lane, own.laneColour)))")
            }
        }
        return made + marks
    }

    private static func native(_ colour: String?) -> String {
        guard let colour, colour.count == 7, let value = Int(colour.dropFirst(), radix: 16) else { return "0" }
        return "colour(\(value >> 16), \(value >> 8 & 0xFF), \(value & 0xFF))"
    }

    /// As Lua has it.
    static func quoted(_ text: String) -> String {
        var made = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": made += "\\\""
            case "\\": made += "\\\\"
            case _ where scalar.value < 32 || scalar.value == 127: made += String(format: "\\%03d", scalar.value)
            default: made.unicodeScalars.append(scalar)
            }
        }
        return made + "\""
    }

    /// The whole of a script: what it does, then the answer, which is moved into
    /// place once it's all there.
    private static func script(_ changes: String, answering path: String) -> String {
        """
        -- Made by Markery, to sync a track with the project that's open.
        local r = reaper
        local out = \(quoted(path))
        local function text(s)
          return '"' .. s:gsub('[%c"\\\\]', function(c) return string.format("\\\\u%04x", c:byte()) end) .. '"'
        end
        local function number(n) return (string.format("%.12f", n):gsub(",", ".")) end
        local function find(id)
          local mark = r.GetRegionOrMarker(0, -1, id)
          if not mark then error("gone", 0) end
          return mark
        end
        local function colour(red, green, blue) return r.ColorToNative(red, green, blue) | 0x1000000 end
        local function lane(place, name, shade)
          if r.GetSetProjectInfo(0, "RULER_LANE_COUNT", 0, false) <= place then
            r.GetSetProjectInfo(0, "RULER_LANE_COUNT", place + 1, true)
          end
          r.GetSetProjectInfo_String(0, "RULER_LANE_NAME:" .. place, name, true)
          if shade ~= 0 then r.GetSetProjectInfo(0, "RULER_LANE_COLOR:" .. place, shade, true) end
        end
        local function set(id, what, value) r.SetRegionOrMarkerInfo_Value(0, find(id), what, value) end
        local function name(id, value) r.GetSetRegionOrMarkerInfo_String(0, find(id), "P_NAME", value, true) end
        local function move(id, start, finish)
          local isRegion = r.GetRegionOrMarkerInfo_Value(0, find(id), "B_ISREGION") ~= 0
          -- the end first if it's going later, so that it's never before the start
          if isRegion and finish > r.GetRegionOrMarkerInfo_Value(0, find(id), "D_ENDPOS") then
            set(id, "D_ENDPOS", finish)
            set(id, "D_STARTPOS", start)
          else
            set(id, "D_STARTPOS", start)
          end
          if isRegion then set(id, "D_ENDPOS", finish) end
        end
        local function remove(id)
          r.DeleteProjectMarkerByIndex(0, math.floor(r.GetRegionOrMarkerInfo_Value(0, find(id), "I_INDEX")))
        end
        local function add(isRegion, start, finish, called, want, shade, place)
          local mark = r.AddRegionOrMarker(0, isRegion, start, finish, called, want, shade)
          if not mark then error("wouldn't add a marker", 0) end
          r.SetRegionOrMarkerInfo_Value(0, mark, "I_LANENUMBER", place)
        end
        local ok, answer = pcall(function()
          if not r.AddRegionOrMarker then error("old", 0) end
          \(changes)
          local _, path = r.EnumProjects(-1)
          local lanes, marks = {}, {}
          for place = 0, math.floor(r.GetSetProjectInfo(0, "RULER_LANE_COUNT", 0, false)) - 1 do
            local _, called = r.GetSetProjectInfo_String(0, "RULER_LANE_NAME:" .. place, "", false)
            local usual = r.GetSetProjectInfo(0, "RULER_LANE_DEFAULT:" .. place, 0, false)
            lanes[#lanes + 1] = string.format('{"name":%s,"usual":%d}', text(called), math.floor(usual))
          end
          for index = 0, r.GetNumRegionsOrMarkers(0) - 1 do
            local mark = r.GetRegionOrMarker(0, index, "")
            local function value(what) return r.GetRegionOrMarkerInfo_Value(0, mark, what) end
            local _, id = r.GetSetRegionOrMarkerInfo_String(0, mark, "GUID", "", false)
            local _, called = r.GetSetRegionOrMarkerInfo_String(0, mark, "P_NAME", "", false)
            local shade = math.floor(value("I_CUSTOMCOLOR"))
            local rest = ""
            if value("B_ISREGION") ~= 0 then rest = ',"end":' .. number(value("D_ENDPOS")) end
            if shade & 0x1000000 ~= 0 then
              rest = rest .. string.format(',"colour":"#%02X%02X%02X"', r.ColorFromNative(shade & 0xFFFFFF))
            end
            marks[#marks + 1] = string.format('{"id":%s,"name":%s,"time":%s,"lane":%d%s}', text(id), text(called),
              number(value("D_STARTPOS")), math.floor(value("I_LANENUMBER")), rest)
          end
          return string.format('{"path":%s,"start":%s,"length":%s,"lanes":[%s],"marks":[%s]}', text(path),
            number(r.GetProjectTimeOffset(0, false)), number(r.GetProjectLength(0)), table.concat(lanes, ","),
            table.concat(marks, ","))
        end)
        if not ok then answer = '{"problem":' .. text(tostring(answer)) .. '}' end
        local file = io.open(out .. ".part", "w")
        if file then
          file:write(answer)
          file:close()
          os.rename(out .. ".part", out)
        end

        """
    }

    private static func answer(_ data: Data) throws -> Open {
        struct Problem: Decodable { var problem: String }
        // names can be in something older than UTF-8
        let data = Data(String(decoding: data, as: UTF8.self).utf8)
        if let problem = try? JSONDecoder().decode(Problem.self, from: data) {
            switch problem.problem {
            case "old": throw Failure("This needs Reaper 7.72 or later.")
            case "another": throw Failure("Another project has been opened in Reaper since. Try again.")
            case "gone": throw Failure("A marker was deleted in Reaper while it was syncing. Try again.")
            default: throw Failure("Reaper couldn't do it: \(problem.problem)")
            }
        }
        guard let open = try? JSONDecoder().decode(Open.self, from: data) else {
            throw Failure("Reaper's answer couldn't be read.")
        }
        return open
    }
}
