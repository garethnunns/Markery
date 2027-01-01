import Foundation
import MarkeryModel

/// What's different between a track here and in grandMA3, and which of them
/// changed it since they were last the same.
extension GrandMA3 {
    /// What both had when they were last synced, kept with the track.
    public struct Synced: Codable, Equatable, Sendable {
        public struct Cue: Codable, Equatable, Sendable {
            public var number: Double
            public var name: String?
            public var inFade: Double?
            public var outFade: Double?
        }
        public struct Event: Codable, Equatable, Sendable {
            public var time: Double
            public var cue: Double?
            /// The marker, section or line it's from.
            public var from: String?
            /// It's the end of a hit.
            public var isOff: Bool?
            /// Where a fader goes, or what's written in the marker track.
            public var level: Double?
            public var name: String?
        }
        public struct Track: Codable, Equatable, Sendable {
            /// The lane's id, or one of `Track`'s own.
            public var source: String
            public var sequence: String
            public var number: Int?
            /// A `Style`: what the lane is there.
            public var style: String?
            public var cues: [Cue] = []
            public var events: [Event] = []
        }
        /// In seconds since 1970.
        public var at: Double
        public var show: String?
        public var timecode: Int
        public var name: String
        public var start: Double?
        public var tracks: [Track] = []

        public var date: Date { Date(timeIntervalSince1970: at) }
        /// What a lane was there, the last time.
        public func style(of lane: String) -> Style? { track(lane)?.style.flatMap(Style.init) }
        func track(_ source: String) -> Track? { tracks.first { $0.source == source } }

        public init?(text: String?) {
            guard let text, let read = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { return nil }
            self = read
        }
        init(at: Double, show: String?, timecode: Int, name: String) {
            (self.at, self.show, self.timecode, self.name) = (at, show, timecode, name)
        }
        public var text: String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    /// One thing that isn't the same in both.
    public struct Difference: Identifiable, Equatable, Sendable {
        public enum Kind: Sendable { case new, changed, deleted }
        /// Which of them changed it.
        public enum From: Sendable { case markery, grandMA3, both }
        /// Makes grandMA3 as Markery is, or Markery as grandMA3 is, or neither.
        public enum Way: Sendable { case send, bring, leave }
        public enum What: Hashable, Sendable {
            case start, event, time, cue, curve, lane, markers
            case name(Double)
            case inFade(Double)
            case outFade(Double)
        }
        public var id: String
        public var source: String
        /// The lane's name, or nothing for the track itself.
        public var lane: String
        public var what: What
        public var kind: Kind
        public var from: From
        /// What it's about: a cue, or a time.
        public var title: String
        public var markery: String?
        public var grandMA3: String?
        public var ways: [Way] = [.send, .bring, .leave]
        /// What's done if nobody says.
        public var way = Way.leave
        /// It goes with another, as the end of a new hit does.
        public var follows: String?
        /// Which events, by their places in both tracks.
        var ours: Int?
        var theirs: Int?
    }

    /// What grandMA3 has of one of a track's sequences.
    struct Theirs: Equatable, Sendable {
        struct Event: Equatable, Sendable {
            var id: String
            var time: Double
            var cue: Double?
            var level: Double?
            var name: String?
            var length: Double?
        }
        var cues: [Track.Cue] = []
        var events: [Event] = []
    }

    static let soon = 0.002

    // MARK: Comparing

    /// Which of two lists of events are the same ones, by their places. Those
    /// at the same time are, then those that fire the same cue, in order if
    /// they've moved together, or else the nearest.
    static func pairs(
        _ first: [(time: Double, cue: Double?)], _ second: [(time: Double, cue: Double?)], isExact: Bool = false
    ) -> [Int: Int] {
        var pairs: [Int: Int] = [:]
        var left = Array(second.indices).sorted { second[$0].time < second[$1].time }
        func pair(_ place: Int, _ other: Int) {
            pairs[place] = left.remove(at: other)
        }
        for sameCue in [true, false] {
            for place in first.indices.sorted(by: { first[$0].time < first[$1].time }) where pairs[place] == nil {
                let time = first[place].time
                // the first that could be, as there can be thousands
                var (low, high) = (0, left.count)
                while low < high {
                    let middle = (low + high) / 2
                    if second[left[middle]].time < time - soon { low = middle + 1 } else { high = middle }
                }
                let near = left[low...].indices.prefix { second[left[$0]].time <= time + soon }
                if let other = near.first(where: { !sameCue || second[left[$0]].cue == first[place].cue }) {
                    pair(place, other)
                }
            }
        }
        guard !isExact else { return pairs }
        let cues = Set(left.map { second[$0].cue })
        for cue in cues {
            let mine = first.indices.filter { pairs[$0] == nil && first[$0].cue == cue }
                .sorted { first[$0].time < first[$1].time }
            let others = left.filter { second[$0].cue == cue }
            // all of them moved along together, or the only one of its cue did
            let shifts = zip(mine, others).map { second[$1].time - first[$0].time }
            if mine.count == others.count, (shifts.max() ?? 0) - (shifts.min() ?? 0) < 1 {
                for (place, other) in zip(mine, others) { pairs[place] = other }
                left.removeAll(where: others.contains)
                continue
            }
            var near: [(gap: Double, mine: Int, other: Int)] = []
            for place in mine {
                for other in others {
                    let gap = abs(first[place].time - second[other].time)
                    if gap < 1 { near.append((gap, place, other)) }
                }
            }
            var used: Set<Int> = []
            for one in near.sorted(by: { ($0.gap, $0.mine) < ($1.gap, $1.mine) })
            where pairs[one.mine] == nil && !used.contains(one.other) {
                pairs[one.mine] = one.other
                used.insert(one.other)
            }
            left.removeAll(where: used.contains)
        }
        return pairs
    }

    static func isNear(_ a: Double?, _ b: Double?, _ gap: Double = 0.005) -> Bool { abs((a ?? 0) - (b ?? 0)) <= gap }

    /// Who changed something that isn't the same: nobody knows if it was never
    /// synced.
    private static func from(_ isOurs: Bool?, _ isTheirs: Bool?) -> Difference.From {
        switch (isOurs, isTheirs) {
        case (false, true): .markery
        case (true, false): .grandMA3
        default: .both
        }
    }

    /// What's different in one of a track's sequences.
    static func differences(_ track: Track, _ theirs: Theirs, since base: Synced.Track?) -> [Difference] {
        var found: [Difference] = []
        func add(
            _ what: Difference.What, _ key: String, _ kind: Difference.Kind, _ from: Difference.From, _ title: String,
            _ ours: String?, _ there: String?, canBring: Bool = true
        ) {
            var one = Difference(
                id: "\(track.source) \(key)", source: track.source, lane: track.lane, what: what, kind: kind,
                from: from, title: title, markery: ours, grandMA3: there)
            if !canBring { one.ways.removeAll { $0 == .bring } }
            one.way = from == .markery ? .send : from == .grandMA3 && canBring ? .bring : .leave
            found.append(one)
        }

        if track.style == .fader {
            let (ours, there) = (track.events, theirs.events.filter { $0.level != nil })
            func same<A, B>(_ a: [A], _ b: [B], _ x: (A) -> (Double, Double?), _ y: (B) -> (Double, Double?)) -> Bool {
                a.count == b.count
                    && zip(a, b).allSatisfy { isNear(x($0).0, y($1).0, soon) && isNear(x($0).1, y($1).1, 0.02) }
            }
            guard !same(ours, there, { ($0.time, $0.level) }, { ($0.time, $0.level) }) else { return [] }
            let from =
                there.isEmpty
                ? .markery
                : Self.from(
                    base.map { same($0.events, ours, { ($0.time, $0.level) }, { ($0.time, $0.level) }) },
                    base.map { same($0.events, there, { ($0.time, $0.level) }, { ($0.time, $0.level) }) })
            add(
                .curve, "curve", there.isEmpty ? .new : .changed, from, "Curve", "\(ours.count) moves",
                there.isEmpty ? nil : "\(there.count) moves", canBring: !there.isEmpty)
            return found
        }

        let canBring = track.source != Track.lyrics
        let offs = Set(track.cues.filter(\.isOff).map(\.number))
        // one that's hit has one cue, whatever its events say
        func cue(_ number: Double?) -> Double? { track.style == .hits ? 1 : number }
        let ours = track.events.map { (time: $0.time, cue: cue($0.cue)) }
        let there = theirs.events.map { (time: $0.time, cue: cue($0.cue)) }
        let was = (base?.events ?? []).map { (time: $0.time, cue: cue($0.cue)) }

        // which of ours each was, by its marker if it's known
        var wasOurs: [Int: Int] = [:]
        if let base {
            let known = Dictionary(
                base.events.enumerated().compactMap { place, event in
                    event.from.map { ("\($0) \(event.isOff == true)", place) }
                }
            ) { first, _ in first }
            for (place, event) in track.events.enumerated() where !event.from.isEmpty {
                wasOurs[place] = known["\(event.from) \(event.isOff)"]
            }
            let mine = ours.indices.filter { wasOurs[$0] == nil }
            let taken = Set(wasOurs.values)
            // one with a marker that has gone isn't another that's new
            let rest = was.indices.filter { !taken.contains($0) && base.events[$0].from == nil }
            for (place, other) in pairs(mine.map { ours[$0] }, rest.map { was[$0] }) {
                wasOurs[mine[place]] = rest[other]
            }
        }
        let wasTheirs = pairs(there, was)
        let theirsNow = Dictionary(wasTheirs.map { ($1, $0) }) { first, _ in first }
        // what's the same now is, whatever it was
        var theirsOf = pairs(ours, there, isExact: true).filter { ours[$0].cue == there[$1].cue }
        var used = Set(theirsOf.values)
        for (place, old) in wasOurs.sorted(by: { $0.key < $1.key }) where theirsOf[place] == nil {
            guard let other = theirsNow[old], used.insert(other).inserted else { continue }
            theirsOf[place] = other
        }
        if base == nil {
            let (mine, others) = (
                ours.indices.filter { theirsOf[$0] == nil }, there.indices.filter { !used.contains($0) }
            )
            for (place, other) in pairs(mine.map { ours[$0] }, others.map { there[$0] }) {
                theirsOf[mine[place]] = others[other]
            }
        }

        /// 1:02.35
        func clock(_ time: Double) -> String {
            let hundredths = Int((max(0, time) * 100).rounded())
            return String(format: "%d:%02d.%02d", hundredths / 6_000, hundredths / 100 % 60, hundredths % 100)
        }
        func name(_ number: Double?) -> String {
            guard track.style != .hits, let number else { return "" }
            let name =
                track.cues.first { $0.number == number }?.name ?? theirs.cues.first { $0.number == number }?.name
                ?? ""
            let own = "Cue \(key(number))"
            return name.isEmpty || name == own ? own : "\(own), \(name)"
        }
        func title(_ event: (time: Double, cue: Double?)) -> String { track.style == .hits ? "Hit" : name(event.cue) }

        for place in ours.indices {
            let event = track.events[place]
            let own = ours[place]
            let isRepeat = event.from.contains(Track.repeated)
            let id = event.from.isEmpty ? "\(place)" : event.from + (event.isOff ? " off" : "")
            guard let other = theirsOf[place] else {
                let old = wasOurs[place]
                let isSame = old.map { isNear(was[$0].time, own.time, soon) && was[$0].cue == own.cue }
                add(
                    .event, "event \(id)", old == nil ? .new : .deleted,
                    old == nil ? .markery : isSame == true ? .grandMA3 : .both, title(own), clock(own.time), nil,
                    canBring: canBring && old != nil && !isRepeat)
                found[found.count - 1].ours = place
                continue
            }
            let (now, old) = (there[other], wasOurs[place].map { was[$0] })
            if !isNear(own.time, now.time, soon) {
                add(
                    .time, "time \(id)", .changed,
                    from(old.map { isNear($0.time, own.time, soon) }, old.map { isNear($0.time, now.time, soon) }),
                    title(own), clock(own.time), clock(now.time), canBring: canBring && !isRepeat)
                (found[found.count - 1].ours, found[found.count - 1].theirs) = (place, other)
            }
            if own.cue != now.cue {
                add(
                    .cue, "cue \(id)", .changed, from(old.map { $0.cue == own.cue }, old.map { $0.cue == now.cue }),
                    clock(own.time), name(own.cue), now.cue == nil ? "No cue" : name(now.cue),
                    canBring: track.style == .cues && canBring && !isRepeat && !track.isMain && now.cue != nil)
                (found[found.count - 1].ours, found[found.count - 1].theirs) = (place, other)
            }
        }
        let matched = Set(theirsOf.values)
        for other in there.indices where !matched.contains(other) {
            let now = there[other]
            // with no cue, it's something of their own
            if now.cue == nil { continue }
            let old = wasTheirs[other]
            let isDeleted = old != nil
            let isSame = old.map { isNear(was[$0].time, now.time, soon) && was[$0].cue == now.cue } ?? true
            add(
                .event, "event in grandMA3 \(theirs.events[other].id)", isDeleted ? .deleted : .new,
                isDeleted ? isSame ? .markery : .both : .grandMA3, title(now), nil, clock(now.time), canBring: canBring)
            found[found.count - 1].theirs = other
        }
        if track.style == .stack { follow(&found, track, theirs, offs) }

        // the cues they both have
        let known = Dictionary(theirs.cues.map { ($0.number, $0) }) { first, _ in first }
        let before = Dictionary((base?.cues ?? []).map { ($0.number, $0) }) { first, _ in first }
        for cue in track.cues {
            guard let now = known[cue.number] else { continue }
            let old = before[cue.number]
            let called = name(cue.number).isEmpty ? "Its cue" : name(cue.number)
            if !cue.isOff, track.style != .hits, cue.name != now.name {
                add(
                    .name(cue.number), "name \(key(cue.number))", .changed,
                    from(old?.name.map { $0 == cue.name }, old?.name.map { $0 == now.name }),
                    "Cue \(key(cue.number)) name", cue.name, now.name, canBring: canBring)
            }
            func fade(_ what: Difference.What, _ word: String, _ field: KeyPath<Track.Cue, Double?>, _ was: Double?) {
                let (own, there) = (cue[keyPath: field], now[keyPath: field])
                guard !isNear(own, there) else { return }
                // in grandMA3 it's the same as the fade in until somebody sets it
                if word == "out", own == nil, isNear(there, now.inFade) { return }
                // nobody has said what it is here, so it isn't Markery's to change
                let who =
                    old == nil && own == nil
                    ? Difference.From.grandMA3
                    : from(
                        old.map { _ in isNear(was, own) }, old.map { _ in isNear(was, there) })
                add(
                    what, "\(word) \(key(cue.number))", .changed, who, "\(called) fade \(word)", seconds(own),
                    seconds(there), canBring: canBring && (!track.isMain || word == "in"))
            }
            fade(.inFade(cue.number), "in", \.inFade, old?.inFade)
            fade(.outFade(cue.number), "out", \.outFade, old?.outFade)
        }
        return found
    }

    /// The end of a hit goes with its start if they're both new, or both gone.
    private static func follow(_ found: inout [Difference], _ track: Track, _ theirs: Theirs, _ offs: Set<Double>) {
        let order = theirs.events.indices.sorted { theirs.events[$0].time < theirs.events[$1].time }
        for place in found.indices where found[place].what == .event {
            var lead: Int?
            if let ours = found[place].ours, track.events[ours].isOff {
                lead = found.firstIndex { other in
                    guard other.what == .event, other.kind == found[place].kind, let on = other.ours else {
                        return false
                    }
                    return !track.events[on].isOff && !track.events[on].from.isEmpty
                        && track.events[on].from == track.events[ours].from
                }
            } else if let their = found[place].theirs, theirs.events[their].cue.map(offs.contains) == true,
                let at = order.firstIndex(of: their), at > 0
            {
                let on = order[at - 1]
                lead = found.firstIndex {
                    $0.what == .event && $0.kind == found[place].kind && $0.theirs == on && $0.ours == nil
                }
            }
            if let lead { found[place].follows = found[lead].id }
        }
    }

    private static func seconds(_ fade: Double?) -> String {
        "\((fade ?? 0).formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_GB")))) s"
    }

    /// The sections in the timecode's marker track, which are only ever sent.
    static func differences(
        _ sections: [TrackSheet.Section], _ there: [Theirs.Event], since base: Synced.Track?
    ) -> [Difference] {
        let ours = markers(sections)
        func same(_ a: [Theirs.Event], _ b: [Theirs.Event]) -> Bool {
            a.count == b.count
                && zip(a, b).allSatisfy {
                    isNear($0.time, $1.time, soon) && $0.name == $1.name && isNear($0.length, $1.length, soon)
                }
        }
        guard !ours.isEmpty, !same(ours, there) else { return [] }
        let was = base?.events.map { Theirs.Event(id: "", time: $0.time, length: $0.level) }
        func moved(_ events: [Theirs.Event]) -> Bool? {
            was.map { was in
                was.count == events.count && zip(was, events).allSatisfy { isNear($0.time, $1.time, soon) }
                    && zip(base?.events ?? [], events).allSatisfy { $0.name == $1.name }
            }
        }
        let who = there.isEmpty ? .markery : from(moved(ours), moved(there))
        return [
            Difference(
                id: Track.markers, source: Track.markers, lane: "", what: .markers,
                kind: there.isEmpty ? .new : .changed,
                from: who, title: "Sections in its marker track", markery: "\(ours.count)",
                grandMA3: there.isEmpty ? nil : "\(there.count)", ways: [.send, .leave],
                way: who == .markery ? .send : .leave)
        ]
    }

    static func markers(_ sections: [TrackSheet.Section]) -> [Theirs.Event] {
        sections.map {
            let length = ($0.end - $0.time).seconds
            return .init(id: "", time: $0.time.seconds, name: tidy($0.name), length: length > 0 ? length : nil)
        }
    }

    // MARK: Keeping

    /// Gives markers that haven't a number of their own the cue they had last
    /// time, so that adding one doesn't change which cues the rest fire.
    static func numbered(_ lane: TrackSheet.Lane, _ style: Style, since base: Synced.Track?) -> TrackSheet.Lane {
        guard let base, style == .cues || style == .stack else { return lane }
        var lane = lane
        let was = Dictionary(
            base.events.filter { $0.isOff != true }.compactMap { event in event.from.map { ($0, event.cue) } }
        ) { first, _ in first }
        var old: [Int: Double] = [:]
        for (place, marker) in lane.markers.enumerated() where marker.number.isEmpty {
            if let number = was[marker.id] ?? nil { old[place] = number }
        }
        guard !old.isEmpty else { return lane }
        if style == .cues {
            for (place, number) in old { lane.markers[place].number = key(number) }
            let filled = CueNumber.fill(lane.markers.map(\.number))
            for place in lane.markers.indices { lane.markers[place].number = filled[place] }
            return lane
        }
        // one that has been made different from the others in its cue isn't it any more
        func looks(_ place: Int) -> (name: String, fades: Fades) {
            let marker = lane.markers[place]
            let fades = marker.fades.over(lane.fades)
            return (marker.name, marker.length.map { fades.inside($0).fades } ?? fades)
        }
        func isLike(_ a: (name: String, fades: Fades), _ b: (name: String, fades: Fades)) -> Bool {
            func near(_ a: Ticks?, _ b: Ticks?) -> Bool {
                let (a, b) = (a?.seconds ?? 0, b?.seconds ?? 0)
                return abs(a - b) <= max(0.02, max(a, b) * 0.15)
            }
            return a.name == b.name && near(a.fades.fadeIn, b.fades.fadeIn) && near(a.fades.fadeOut, b.fades.fadeOut)
        }
        var kept: [(number: Double, looks: (name: String, fades: Fades))] = []
        for (number, places) in Dictionary(grouping: old.keys, by: { old[$0]! }).sorted(by: { $0.key < $1.key }) {
            let places = places.sorted()
            let cue = base.cues.first { $0.number == number }
            let first =
                places.first { place in
                    let own = looks(place)
                    return [tidy(own.name), tidy(lane.name)].first { !$0.isEmpty } == cue?.name
                        && isNear(own.fades.fadeIn?.seconds, cue?.inFade, 0.02)
                        && isNear(own.fades.fadeOut?.seconds, cue?.outFade, 0.02)
                } ?? places[0]
            let own = looks(first)
            kept.append((number, own))
            for place in places {
                if isLike(looks(place), own) { lane.markers[place].number = key(number) } else { old[place] = nil }
            }
        }
        var last = (base.cues.map(\.number) + lane.markers.compactMap { CueNumber.read($0.number) }).max() ?? 0
        // a pattern's repeats are the same hit, and those with no name never are
        var byHit: [String: String] = [:]
        for marker in lane.markers where !marker.hit.isEmpty && !marker.number.isEmpty {
            byHit[marker.hit] = marker.number
        }
        for place in lane.markers.indices where lane.markers[place].number.isEmpty {
            let own = looks(place)
            let named = own.name.isEmpty ? nil : kept.first { isLike($0.looks, own) }
            if let same = byHit[lane.markers[place].hit] ?? named.map({ key($0.number) }) {
                lane.markers[place].number = same
                continue
            }
            last = last.rounded(.down) + 1
            lane.markers[place].number = key(last)
            if !lane.markers[place].hit.isEmpty { byHit[lane.markers[place].hit] = key(last) }
            kept.append((last, own))
            // and one for it going
            last += 1
        }
        return lane
    }

    /// What they both have now. What's still different is left as it was, so
    /// next time it's known who changed it.
    public static func synced(_ plan: Plan, since base: Synced?, at date: Date) -> Synced? {
        guard let timecode = plan.number else { return nil }
        var now = Synced(at: date.timeIntervalSince1970, show: plan.show, timecode: timecode, name: plan.timecode)
        let left = Dictionary(grouping: plan.differences, by: \.source)
        now.start = plan.differences.contains { $0.what == .start } ? base?.start : plan.change.offsetSeconds
        for track in plan.tracks where track.number != nil {
            let (old, different) = (base?.track(track.source), left[track.source] ?? [])
            var made = Synced.Track(source: track.source, sequence: track.found ?? track.sequence, number: track.number)
            made.style = track.style.rawValue
            if track.style == .fader {
                made.events =
                    different.isEmpty ? track.events.map { .init(time: $0.time, level: $0.level) } : old?.events ?? []
                now.tracks.append(made)
                continue
            }
            let whats = Set(different.map(\.what))
            let missing = Set(track.newCues.map(\.number))
            for cue in track.cues where !missing.contains(cue.number) {
                let was = old?.cues.first { $0.number == cue.number }
                let isNew = was == nil
                made.cues.append(
                    .init(
                        number: cue.number, name: whats.contains(.name(cue.number)) ? was?.name : cue.name,
                        inFade: whats.contains(.inFade(cue.number)) ? isNew ? nil : was?.inFade : cue.inFade ?? 0,
                        outFade: whats.contains(.outFade(cue.number)) ? isNew ? nil : was?.outFade : cue.outFade ?? 0))
            }
            // one that was never the same has no base to go by
            made.cues.removeAll { cue in
                old?.cues.contains { $0.number == cue.number } != true
                    && !whats.isDisjoint(with: [.inFade(cue.number), .outFade(cue.number)])
            }
            let unlike = Set(different.compactMap { $0.what == .start ? nil : $0.ours })
            for (place, event) in track.events.enumerated() where !unlike.contains(place) {
                made.events.append(
                    .init(
                        time: event.time, cue: event.cue, from: event.from.isEmpty ? nil : event.from,
                        isOff: event.isOff ? true : nil))
            }
            // those that aren't the same keep what they were
            let has = Set(made.events.compactMap { event in event.from.map { "\($0) \(event.isOff == true)" } })
            let places = Set(unlike.map { "\(track.events[$0].from) \(track.events[$0].isOff)" })
            let isLeft = different.contains { $0.what == .event && $0.ours == nil && $0.kind == .deleted }
            made.events += (old?.events ?? []).filter { event in
                guard let from = event.from else { return false }
                let id = "\(from) \(event.isOff == true)"
                return !has.contains(id) && (places.contains(id) || isLeft)
            }
            now.tracks.append(made)
        }
        if !plan.sections.isEmpty {
            if left[Track.markers] == nil {
                var made = Synced.Track(source: Track.markers, sequence: "")
                made.events = markers(plan.sections).map { .init(time: $0.time, level: $0.length, name: $0.name) }
                now.tracks.append(made)
            } else if let old = base?.track(Track.markers) {
                now.tracks.append(old)
            }
        }
        // what's left out this time may not be the next
        let has = Set(now.tracks.map(\.source))
        now.tracks += (base?.tracks ?? []).filter { !has.contains($0.source) }
        return now
    }

    // MARK: Bringing

    /// The changes that bring what's chosen into the project.
    public static func bring(
        _ plan: Plan, _ ways: [String: Difference.Way], into track: String, in project: Project
    ) -> [Change] {
        var sets: [String: Change] = [:]
        var order: [String] = []
        func set(_ id: String, _ change: (Change) -> Change) {
            if sets[id] == nil { order.append(id) }
            sets[id] = change(sets[id] ?? Change(id))
        }
        func add(_ change: Change) { set(change.id) { _ in change } }
        let wanted = plan.differences.filter { way(of: $0, ways) == .bring }
        let rate = project.all(.project).first?[.frameRate] ?? .fps25
        if wanted.contains(where: { $0.what == .start }), let start = plan.startThere {
            let time = Ticks(seconds: start) + Ticks(rate.ticksPerFrame / 2)
            set(track) { $0.setting(.startTimecode, MarkeryModel.Timecode(at: time, rate: rate).description) }
        }
        var made: [Change] = []
        var names: [String: String] = [:]
        for one in wanted where one.what == .lane {
            guard var sheet = plan.others.first(where: { $0.source == one.source })?.sheet else { continue }
            sheet.desk.short = ""
            made += sheet.changes(for: track, in: project, taking: [.markers], replacing: false, lanes: &names)
        }

        for own in plan.tracks {
            let wanted = wanted.filter { $0.source == own.source }
            guard !wanted.isEmpty else { continue }
            let isSections = own.source == Track.sections
            let offs = Set(own.cues.filter(\.isOff).map(\.number))
            func fade(_ seconds: Double?) -> FadeLength { .time(Ticks(seconds: seconds ?? 0)) }
            func named(_ cue: Track.Cue) -> String? {
                [key(cue.number), ""].contains { "Cue \($0)" == cue.name }
                    || cue.name == tidy(own.lane) && own.style == .stack
                    ? nil : cue.name
            }
            /// A marker, whichever of its repeats it is.
            func base(_ from: String) -> String { String(from.split(separator: Track.repeated).first ?? "") }
            func markers(firing number: Double) -> Set<String> {
                Set(own.events.filter { $0.cue == number && !$0.from.isEmpty }.map { base($0.from) })
            }
            let theirs = own.there
            let inOrder = theirs.events.indices.sorted { theirs.events[$0].time < theirs.events[$1].time }
            /// When the hit that starts with one of theirs goes off.
            func end(after place: Int) -> Double? {
                guard let at = inOrder.firstIndex(of: place), at + 1 < inOrder.count else { return nil }
                let next = theirs.events[inOrder[at + 1]]
                return next.cue.map(offs.contains) == true ? next.time : nil
            }
            func fall(_ number: Double?) -> Double {
                // the cue after it lets it go, over its out fade
                guard let number, let off = offs.filter({ $0 > number }).min() else { return 0 }
                return theirs.cues.first { $0.number == off }?.outFade ?? 0
            }

            var moved: [String: (on: Double?, off: Double?, isCut: Bool)] = [:]
            for one in wanted {
                switch one.what {
                case .time:
                    guard let ours = one.ours, let there = one.theirs else { continue }
                    let (event, time) = (own.events[ours], theirs.events[there].time)
                    var now = moved[event.from] ?? (nil, nil, false)
                    if event.isOff { now.off = time } else { now.on = time }
                    moved[event.from] = now
                case .event where one.ours != nil:
                    let event = own.events[one.ours!]
                    if event.isOff {
                        moved[event.from, default: (nil, nil, false)].isCut = true
                    } else {
                        add(.remove(event.from))
                    }
                case .event:
                    let event = theirs.events[one.theirs!]
                    let cue = theirs.cues.first { $0.number == event.cue }
                    if event.cue.map(offs.contains) == true {
                        // the end of a hit that hadn't one
                        guard one.follows == nil,
                            let on = own.events.last(where: { !$0.isOff && $0.time < event.time && !$0.from.isEmpty })
                        else { continue }
                        moved[on.from, default: (nil, nil, false)].off = event.time
                        continue
                    }
                    let time = Ticks(seconds: event.time)
                    if isSections {
                        let count = project.all(.section, of: .track, track).count + sets.count
                        add(
                            Change(new: .section).setting(.track, track).setting(.time, time)
                                .setting(.name, cue.flatMap(named) ?? "").setting(.number, event.cue.map(key))
                                .setting(.fadeIn, (cue?.inFade ?? 0) > 0 ? fade(cue?.inFade) : nil)
                                .setting(.colour, Colours.lanes[count % Colours.lanes.count].1))
                        continue
                    }
                    var new = Change(new: .marker).setting(.track, track).setting(.lane, own.source).setting(
                        .time, time)
                    if own.style != .hits {
                        new = new.setting(.name, cue.flatMap(named)).setting(.number, event.cue.map(key))
                        if let there = cue?.inFade, there > 0 { new = new.setting(.fadeIn, fade(there)) }
                        if let there = cue?.outFade, there > 0 { new = new.setting(.fadeOut, fade(there)) }
                    }
                    if own.style == .stack, let end = end(after: one.theirs!) {
                        new = new.setting(.length, Ticks(seconds: end - event.time + fall(event.cue)))
                    }
                    add(new)
                case .cue:
                    guard let ours = one.ours, let there = one.theirs, let number = theirs.events[there].cue else {
                        continue
                    }
                    let cue = theirs.cues.first { $0.number == number }
                    set(own.events[ours].from) {
                        $0.setting(.number, key(number)).setting(.name, cue.flatMap(named))
                            .setting(.fadeIn, fade(cue?.inFade)).setting(.fadeOut, fade(cue?.outFade))
                    }
                case .name(let number):
                    guard let cue = theirs.cues.first(where: { $0.number == number }) else { continue }
                    for id in markers(firing: number) {
                        set(id) { $0.setting(.name, isSections ? named(cue) ?? "" : named(cue)) }
                    }
                case .inFade(let number), .outFade(let number):
                    guard let cue = theirs.cues.first(where: { $0.number == number }) else { continue }
                    let isIn = one.what == .inFade(number)
                    // one that's hit has its lane's
                    for id in own.style == .hits ? [own.source] : markers(firing: number) {
                        set(id) { $0.setting(isIn ? .fadeIn : .fadeOut, fade(isIn ? cue.inFade : cue.outFade)) }
                    }
                case .curve:
                    for point in project.all(.point, of: .track, track) where point[.lane] == own.source {
                        add(.remove(point.id))
                    }
                    let points = theirs.events.compactMap { event in
                        event.level.map {
                            CurvePoint(time: Ticks(seconds: event.time), value: min(1, max(0, $0 / 100)))
                        }
                    }
                    for point in Curve(points).points {
                        add(point.setting(Change(new: .point).setting(.track, track).setting(.lane, own.source)))
                    }
                case .start, .lane, .markers: continue
                }
            }
            for (from, now) in moved {
                let on = own.events.first { $0.from == from && !$0.isOff }
                let off = own.events.first { $0.from == from && $0.isOff }
                let start = now.on ?? on?.time ?? 0
                if now.on != nil { set(from) { $0.setting(.time, Ticks(seconds: start)) } }
                // it goes on until it has faded
                if let end = now.off ?? off?.time {
                    let rest = off?.rest ?? fall(on?.cue)
                    set(from) { $0.setting(.length, Ticks(seconds: max(0.01, end - start + rest))) }
                }
                if now.isCut { set(from) { $0.setting(.length, nil) } }
            }
        }
        // what's gone isn't changed as well
        return order.compactMap { sets[$0] } + made
    }

    /// What's known of the track, with the sequences that were just brought as
    /// lanes tied to them, or they'd be sent again as others.
    public static func since(
        _ synced: Synced?, _ plan: Plan, _ ways: [String: Difference.Way], in project: Project
    ) -> Synced? {
        let brought = Set(plan.differences.filter { $0.what == .lane && way(of: $0, ways) == .bring }.map(\.source))
        var tracks: [Synced.Track] = []
        for other in plan.others where brought.contains(other.source) {
            for lane in other.sheet.lanes {
                let isCurve = !lane.curve.isEmpty
                let made = project.all(.lane).sorted(by: .order).first {
                    ($0[.holds] == .curve) == isCurve
                        && ($0[.name] ?? "").localizedCaseInsensitiveCompare(lane.name) == .orderedSame
                }
                guard let made else { continue }
                var track = Synced.Track(source: made.id, sequence: other.sequence, number: other.number)
                let isHit = lane.markers.allSatisfy { $0.number.isEmpty }
                track.style = (isCurve ? Style.fader : lane.isStack ? .stack : isHit ? .hits : .cues).rawValue
                tracks.append(track)
            }
        }
        guard !tracks.isEmpty, let timecode = plan.number else { return synced }
        var since = synced ?? Synced(at: 0, show: plan.show, timecode: timecode, name: plan.timecode)
        since.tracks.removeAll { old in tracks.contains { $0.source == old.source } }
        since.tracks += tracks
        return since
    }

    /// What's being done about a difference, or the one it goes with.
    public static func way(of one: Difference, _ ways: [String: Difference.Way]) -> Difference.Way {
        ways[one.follows ?? one.id] ?? one.way
    }
}

extension GrandMA3.Plan {
    /// What to do about what's left once `plan` has been brought in. Something
    /// that wasn't there before has changed because of it, so it's sent.
    public func ways(
        after plan: Self, _ ways: [String: GrandMA3.Difference.Way]
    ) -> [String: GrandMA3.Difference.Way] {
        let known = Dictionary(
            plan.differences.map { ($0.id, GrandMA3.way(of: $0, ways)) }
        ) { first, _ in first }
        return Dictionary(
            differences.map { one in
                let way = known[one.id] ?? (one.from == .grandMA3 ? .leave : .send)
                return (one.id, way == .bring ? .leave : way)
            }
        ) { first, _ in first }
    }
}
