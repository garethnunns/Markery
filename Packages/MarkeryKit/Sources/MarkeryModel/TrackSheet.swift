import Foundation
import UniformTypeIdentifiers

/// A track as other programs' files can hold it: what's read from one before it
/// goes in a project, and what's taken from a project to write one. Times are
/// from the start of the track.
public struct TrackSheet: Hashable, Sendable {
    public struct Marker: Hashable, Sendable {
        /// In the project it's from. A pattern's repeats have more after it.
        public var id = ""
        public var number = ""
        public var name: String
        public var note = ""
        /// Nil for its lane's.
        public var colour: String?
        public var time: Ticks
        public var length: Ticks?
        /// Its own. What it doesn't say is its lane's.
        public var fades = Fades()
        /// In a cue stack, which hit it is: a repeat has the same as its first.
        public var hit = ""

        public init(
            number: String = "", name: String, note: String = "", colour: String? = nil, time: Ticks,
            length: Ticks? = nil
        ) {
            (self.number, self.name, self.note, self.colour) = (number, name, note, colour)
            (self.time, self.length) = (time, length)
        }

        /// Its number, then its name.
        public var label: String { [number, name].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    public struct Lane: Hashable, Sendable {
        /// In the project it's from, so another program can tell it's the same.
        public var id = ""
        public var name: String
        public var colour: String?
        /// The stem type it follows.
        public var stemType: String?
        public var fades = Fades()
        /// Its markers are hits that go on and off.
        public var isStack = false
        public var markers: [Marker]
        /// What it has in place of markers, if it's a curve.
        public var curve = Curve()

        public var isEmpty: Bool { markers.isEmpty && curve.isEmpty }

        public init(name: String, colour: String? = nil, stemType: String? = nil, markers: [Marker] = []) {
            (self.name, self.colour, self.stemType, self.markers) = (name, colour, stemType, markers)
        }
    }

    public struct Section: Hashable, Sendable {
        /// In the project it's from.
        public var id = ""
        /// Its cue number.
        public var number = ""
        public var name: String
        public var colour: String?
        public var time: Ticks
        public var end: Ticks
        public var fadeIn: Ticks?

        public init(number: String = "", name: String, colour: String? = nil, time: Ticks, end: Ticks) {
            (self.number, self.name, self.colour) = (number, name, colour)
            (self.time, self.end) = (time, end)
        }

        /// Its number, then its name.
        public var label: String { [number, name].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    public struct Lyric: Hashable, Sendable {
        /// In the project it's from.
        public var id = ""
        public var text: String
        public var time: Ticks
        public var end: Ticks

        public init(_ text: String, time: Ticks, end: Ticks) { (self.text, self.time, self.end) = (text, time, end) }
    }

    public struct Stem: Hashable, Sendable {
        public var id = ""
        public var name: String
        public var colour: String?
        public var url: URL
        /// Kept in the project, under a name nobody would know.
        public var isInProject = false
        public var isVideo = false
        /// Of sound: none for a silent video.
        public var channels = 2
        /// How much of its file is played.
        public var length = Ticks(0)
        /// Where in the file it starts, and where in the track. Most are the
        /// whole of a file from the start.
        public var mediaStart = Ticks(0)
        public var time = Ticks(0)
        /// Of the whole file, if that's known.
        public var fileLength: Ticks?
        /// Which of the file's channels, from 1, or nil for the first two.
        public var fileChannels: [Int]?
        /// Whether they're mixed to one.
        public var isMono = false
        /// The only side it's played on, if it's one of a pair.
        public var side: MediaPart.Side?
        public var gain = 1.0
        public var isMuted = false
        public var isSolo = false

        /// Where in the track it ends.
        public var end: Ticks { time + length }
        /// The channels that are played: one, or a left and a right.
        public var picked: [Int] {
            if let fileChannels, !fileChannels.isEmpty { return Array(fileChannels.prefix(2)) }
            return channels > 1 ? [1, 2] : channels == 1 ? [1] : []
        }

        public init(name: String, url: URL) { (self.name, self.url) = (name, url) }
    }

    /// In the project it's from.
    public var id = ""
    public var name: String
    /// The timecode at the start of the track, as a time.
    public var start: Ticks?
    public var rate: TimecodeRate?
    /// The times were timecode, so in a track that starts somewhere else they
    /// move to stay at the same timecode.
    public var countsTimecode = false
    public var length = Ticks(0)
    public var tempo: [Tempo] = []
    public var sections: [Section] = []
    public var lanes: [Lane] = []
    /// A line at a time.
    public var lyrics: [Lyric] = []
    public var stems: [Stem] = []
    /// What it's called in grandMA3.
    public var desk = Desk()
    /// What couldn't be read, in sentences.
    public var notices: [String] = []

    public init(name: String) { self.name = name }

    public var markerCount: Int { lanes.reduce(0) { $0 + $1.markers.count } }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        hasher.combine(lanes)
        hasher.combine(sections)
    }
}

extension Item {
    /// Going by what a file's called, as that says so even while it's missing.
    public var isVideo: Bool { UTType(filenameExtension: self[.fileExtension] ?? "")?.conforms(to: .movie) ?? false }
}

extension Project {
    /// The colour of each lane, by its id. Those linked to a stem type have its
    /// colour, or a shade of it after the first.
    public var laneColours: [String: String] {
        var places: [String: Int] = [:]
        var colours: [String: String] = [:]
        for lane in all(.lane).sorted(by: .order) {
            if let type = lane[.stemType], let stem = self[type]?[.colour] ?? Colours.stem(type) {
                colours[lane.id] = Colours.lane(stem, places[type, default: 0])
                places[type, default: 0] += 1
            } else {
                colours[lane.id] = lane[.colour]
            }
        }
        return colours
    }
}

extension TrackSheet {
    /// What's in a project's track. `find` says where a stem's file is, if it's
    /// there. Its stems are from the version it's set to, or another.
    public init(_ track: Item, version: String? = nil, in project: Project, length: Ticks, find: (Item) -> URL?) {
        self.init(name: track[.name] ?? "Untitled")
        id = track.id
        let rate = project.all(.project).first?[.frameRate] ?? .fps25
        self.rate = rate
        start = Timecode(saved: track[.startTimecode] ?? "", rate: rate).time
        self.length = length
        let grid = TempoMap(project.all(.tempo, of: .track, track.id).compactMap(Tempo.init))
        tempo = grid.points
        let starts = project.all(.section, of: .track, track.id).filter { $0[.time] != nil }.sorted(by: .time)
        let numbers = CueNumber.fill(starts.map { $0[.number] ?? "" })
        sections = starts.enumerated().map { place, section in
            let time = section[.time]!
            let next = place + 1 < starts.count ? starts[place + 1][.time]! : max(length, time)
            var made = Section(
                number: numbers[place], name: section[.name] ?? "", colour: section[.colour], time: time, end: next)
            made.id = section.id
            made.fadeIn = section[.fadeIn]?.time(at: grid.bpm(at: time.seconds))
            return made
        }
        // the repeats of patterns are as good as any others
        let markers = Dictionary(grouping: project.played(in: track.id)) { $0.marker[.lane] ?? "" }
        let colours = project.laneColours
        var repeats: [String: Int] = [:]
        lanes = project.all(.lane).sorted(by: .order).map { lane in
            let own = OwnFades(lane)
            let usual = own.at(grid.bpm(at: 0))
            var made = Lane(
                name: lane[.name] ?? "Untitled",
                colour: colours[lane.id], stemType: lane[.stemType],
                markers: (markers[lane.id] ?? []).sorted { ($0.time, $0.marker.id) < ($1.time, $1.marker.id) }.map {
                    item, time, length in
                    var marker = Marker(
                        number: item[.number] ?? "", name: item[.name] ?? "", note: item[.note] ?? "",
                        colour: item[.colour], time: time, length: length)
                    marker.id = item.id
                    if time != item[.time] {
                        repeats[item.id, default: 0] += 1
                        marker.id += "@\(repeats[item.id]!)"
                    }
                    // where the tempo has changed, the lane's beats take another time
                    let bpm = grid.bpm(at: marker.time.seconds)
                    let whole = OwnFades(item).over(own).at(bpm)
                    marker.fades = OwnFades(item).at(bpm)
                    if whole.fadeIn != usual.fadeIn { marker.fades.fadeIn = whole.fadeIn }
                    if whole.fadeOut != usual.fadeOut { marker.fades.fadeOut = whole.fadeOut }
                    if lane[.holds] == .hits { marker.hit = item.id }
                    return marker
                })
            (made.id, made.fades, made.isStack) = (lane.id, usual, lane[.holds] == .hits)
            if lane[.holds] == .curve {
                (made.markers, made.curve) = ([], project.curve(of: lane.id, in: track.id))
            }
            return made
        }
        lyrics = project.all(.lyric, of: .track, track.id).filter { $0[.time] != nil }.sorted(by: .time).compactMap {
            guard let text = $0[.text], !text.isEmpty, let time = $0[.time] else { return nil }
            var line = Lyric(text, time: time, end: time + ($0[.length] ?? Ticks(0)))
            line.id = $0.id
            return line
        }
        let clips = Dictionary(
            project.all(.clip, of: .version, version ?? track[.version] ?? "").map { ($0[.stem] ?? "", $0) }
        ) { first, _ in first }
        stems = project.all(.stem, of: .track, track.id).sorted(by: .order).compactMap { item in
            guard let clip = clips[item.id], let media = clip[.media].flatMap({ project[$0] }), let url = find(media)
            else { return nil }
            let part = MediaPart(url, clip: clip)
            var stem = Stem(name: item[.name] ?? "Untitled", url: url)
            stem.id = item.id
            stem.colour = item[.stemType].flatMap { project[$0]?[.colour] }
            stem.isInProject = media[.sha256] != nil
            stem.isVideo = media.isVideo && item[.stemType] != StemType.timecode.id
            stem.channels = media[.channels] ?? 2
            stem.fileLength = media[.length]
            (stem.mediaStart, stem.time) = (part.start, part.time)
            stem.length = part.end(of: media[.length] ?? Ticks(0)) - part.time
            (stem.fileChannels, stem.isMono, stem.side) = (part.channels, part.isMono, item[.side])
            stem.gain = (item[.gain] ?? 1) * (clip[.trim] ?? 1)
            // nobody wants to hear timecode
            stem.isMuted = item[.muted] == true || item[.stemType] == StemType.timecode.id
            stem.isSolo = item[.solo] == true
            return stem
        }
    }

    /// Gives sections the numbers they're shown with, so that adding or
    /// removing one doesn't change the others'.
    public static func keepNumbers(of sections: [Item]) -> [Change] {
        let sections = sections.filter { $0[.time] != nil }.sorted(by: .time)
        let own = sections.map { $0[.number] ?? "" }
        return zip(sections, zip(own, CueNumber.fill(own))).compactMap { section, number in
            number.0.isEmpty ? Change(section.id).setting(.number, number.1) : nil
        }
    }

    public enum Part: CaseIterable, Sendable { case markers, sections, tempo, lyrics, start }

    /// Which there's anything of.
    public var parts: Set<Part> {
        Set(
            Part.allCases.filter {
                switch $0 {
                case .markers: lanes.contains { !$0.isEmpty }
                case .sections: !sections.isEmpty
                case .tempo: !tempo.isEmpty
                case .lyrics: !lyrics.isEmpty
                case .start: start != nil
                }
            })
    }

    /// The changes that put it in a track. What the track has already is left
    /// alone and not added twice, unless it's being replaced. A track has one
    /// beat grid, so that always is.
    ///
    /// `lanes` are those that are being added at the same time, by name, with
    /// their ids: tracks share them.
    public func changes(
        for track: String, in project: Project, taking parts: Set<Part>, replacing: Bool,
        lanes made: inout [String: String]
    ) -> [Change] {
        var changes: [Change] = []
        let about = project.all(.project).first
        var rate = about?[.frameRate] ?? .fps25
        // The first track to have one says what it is.
        if parts.contains(.start), let own = self.rate, let about, about[.frameRate] == nil {
            changes.append(Change(about.id).setting(.frameRate, own))
            rate = own
        }
        // Already there, so its own timecode is the one that counts.
        var shift = Ticks(0)
        if let start, let there = project[track] {
            let own = there[.startTimecode].map { Timecode(saved: $0, rate: rate) }
            if countsTimecode, !parts.contains(.start) { shift = start - (own?.time ?? Ticks(0)) }
        }
        if parts.contains(.start), let start {
            let half = Ticks(rate.ticksPerFrame / 2)
            changes.append(
                Change(track).setting(.startTimecode, Timecode(at: start + half, rate: rate).description))
        }
        if !desk.short.isEmpty, project[track]?[.deskShort] == nil {
            changes.append(Change(track).setting(.deskShort, desk.short))
        }
        func near(_ a: Ticks, _ b: Ticks) -> Bool { abs((a - b).value) < Ticks.perSecond / 1000 }

        if parts.contains(.markers) {
            let there = project.all(.marker, of: .track, track)
            if replacing { changes += there.map { .remove($0.id) } }
            var last = project.all(.lane).compactMap { $0[.order] }.max()
            for _ in made { last = Order.between(last, nil) }
            for lane in lanes where !lane.isEmpty {
                let isCurve = !lane.curve.isEmpty
                // one of each can have the same name
                let key = lane.name.lowercased() + (isCurve ? "\n" : "")
                let known = project.all(.lane).sorted(by: .order).first {
                    ($0[.holds] == .curve) == isCurve
                        && ($0[.name] ?? "").localizedCaseInsensitiveCompare(lane.name) == .orderedSame
                }
                let id: String
                if let known {
                    id = known.id
                } else if let new = made[key] {
                    id = new
                } else {
                    last = Order.between(last, nil)
                    let type = lane.stemType ?? StemType.guess(from: lane.name)?.id
                    let colour =
                        type == nil
                        ? Colours.lanes[(project.all(.lane).count + made.count) % Colours.lanes.count].1 : nil
                    let new = lane.fades.setting(Change(new: .lane)).setting(.name, lane.name).setting(.order, last)
                        .setting(.stemType, type).setting(.colour, type == nil ? lane.colour ?? colour : nil)
                        .setting(.holds, isCurve ? .curve : lane.isStack ? .hits : nil)
                    changes.append(new)
                    made[key] = new.id
                    id = new.id
                }
                if isCurve {
                    // two curves in one lane would be neither of them
                    let points = project.all(.point, of: .track, track).filter { $0[.lane] == id }
                    guard replacing || points.isEmpty else { continue }
                    changes += points.map { .remove($0.id) }
                    changes += lane.curve.points.compactMap { point in
                        var point = point
                        point.time = point.time + shift
                        guard point.time >= Ticks(0) else { return nil }
                        return point.setting(Change(new: .point).setting(.track, track).setting(.lane, id))
                    }
                    continue
                }
                let own = replacing ? [] : there.filter { $0[.lane] == id }
                for marker in lane.markers {
                    let time = marker.time + shift
                    guard time >= Ticks(0) else { continue }
                    if own.contains(where: { near($0[.time] ?? Ticks(-1), time) && ($0[.name] ?? "") == marker.name }) {
                        continue
                    }
                    changes.append(
                        marker.fades.setting(Change(new: .marker)).setting(.track, track).setting(.lane, id).setting(
                            .time, time
                        )
                        .setting(.length, marker.length).setting(.name, marker.name.isEmpty ? nil : marker.name)
                        .setting(.number, marker.number.isEmpty ? nil : marker.number)
                        .setting(.note, marker.note.isEmpty ? nil : marker.note).setting(.colour, marker.colour))
                }
            }
        }
        if parts.contains(.sections) {
            let there = project.all(.section, of: .track, track)
            changes += replacing ? there.map { .remove($0.id) } : Self.keepNumbers(of: there)
            for (place, section) in sections.enumerated() {
                let time = section.time + shift
                guard time >= Ticks(0), replacing || !there.contains(where: { near($0[.time] ?? Ticks(-1), time) })
                else { continue }
                changes.append(
                    Change(new: .section).setting(.track, track).setting(.time, time).setting(.name, section.name)
                        .setting(.number, section.number.isEmpty ? nil : section.number)
                        .setting(.fadeIn, section.fadeIn.map(FadeLength.time))
                        .setting(.colour, section.colour ?? Colours.lanes[place % Colours.lanes.count].1))
            }
        }
        if parts.contains(.tempo), !tempo.isEmpty {
            changes += project.all(.tempo, of: .track, track).map { .remove($0.id) }
            for point in tempo {
                var point = point
                point.time = point.time + shift
                changes.append(point.setting(Change(new: .tempo).setting(.track, track)))
            }
        }
        if parts.contains(.lyrics) {
            let there = project.all(.lyric, of: .track, track)
            if replacing { changes += there.map { .remove($0.id) } }
            for line in lyrics {
                let time = line.time + shift
                guard time >= Ticks(0), replacing || !there.contains(where: { near($0[.time] ?? Ticks(-1), time) })
                else { continue }
                changes.append(
                    Change(new: .lyric).setting(.track, track).setting(.time, time).setting(
                        .length, line.end - line.time
                    )
                    .setting(.text, line.text))
            }
        }
        return changes
    }

    /// The lines with ends to be shown by: long enough to see, and gone when
    /// the next one comes.
    public var shownLyrics: [Lyric] {
        lyrics.enumerated().map { place, line in
            let next = place + 1 < lyrics.count ? lyrics[place + 1].time : nil
            var line = line
            line.end = min(max(line.end, line.time + Ticks(seconds: 0.2)), next ?? line.end + Ticks(seconds: 1))
            return line
        }.filter { $0.end > $0.time }
    }
}
