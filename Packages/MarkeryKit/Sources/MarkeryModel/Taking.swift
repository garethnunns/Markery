import Foundation

/// What to take from another project.
public struct Taking: Equatable, Sendable {
    public enum Part: CaseIterable, Sendable { case stems, markers, sections, tempo, lyrics, notes }

    public struct Track: Equatable, Sendable {
        /// Its id in the other project.
        public var id: String
        /// One here to put its parts in, or nil to add it. Stems only come
        /// with one that's added.
        public var into: String?

        public init(_ id: String, into: String? = nil) { (self.id, self.into) = (id, into) }
    }

    public var tracks: [Track]
    public var parts: Set<Part>
    /// Ids in the other project. They come with the tracks' markers in them, or
    /// on their own.
    public var lanes: Set<String>
    /// Takes away what a track that's there has of the same first: its markers
    /// in these lanes, its sections. It has one beat grid, so that always goes.
    public var replaces: Bool

    public init(
        tracks: [Track], parts: Set<Part> = Set(Part.allCases), lanes: Set<String> = [], replaces: Bool = false
    ) {
        (self.tracks, self.parts, self.lanes, self.replaces) = (tracks, parts, lanes, replaces)
    }
}

extension Project {
    /// The tracks in the order of the lists, then those in none.
    public var tracksInOrder: [Item] {
        let listed = all(.list).sorted(by: .order).flatMap { all(.item, of: .list, $0.id).sorted(by: .order) }
            .compactMap { $0[.track].flatMap { self[$0] } }.filter { $0.kind == .track && !$0.isRemoved }
        var seen: Set<String> = []
        return (listed + all(.track).sorted(by: .name)).filter { seen.insert($0.id).inserted }
    }

    /// The files a track plays, in all its versions.
    public func media(of track: String) -> Set<String> {
        let stems = Set(all(.stem, of: .track, track).map(\.id))
        return Set(
            all(.version, of: .track, track).flatMap { all(.clip, of: .version, $0.id) }
                .filter { stems.contains($0[.stem] ?? "") }.compactMap { $0[.media] })
    }
}

extension ProjectFile {
    /// Takes tracks, or parts of them, from another project, as one edit. The
    /// other isn't changed. Audio that's in it is copied into this one, and
    /// what it links to is linked. As with an import, `progress` is told how
    /// many files are done and can throw to stop it. New tracks go at the end
    /// of `list`, if there is one.
    @discardableResult public func perform(
        _ wanted: Taking, from other: ProjectFile, into list: String? = nil,
        progress: (Int) throws -> Void = { _ in }
    ) throws -> Edit? {
        var taker = Taker(file: self, other: other, wanted: wanted)
        try taker.take(into: list, progress: progress)
        let names = wanted.tracks.compactMap { other.project[$0.id]?[.name] }
        let label =
            switch wanted.tracks.count {
            case 0: "Import lanes"
            case 1: "Import \(names.first ?? "a track")"
            default: "Import \(wanted.tracks.count) tracks"
            }
        return try perform("\(label) from \(other.url.deletingPathExtension().lastPathComponent)", taker.changes)
    }
}

/// Copies things with all their fields, the ones this version doesn't know
/// too. What belongs to a track has a new id here, so that taking it twice
/// doesn't undo what's been done to the first.
private struct Taker {
    let file: ProjectFile
    let other: ProjectFile
    let wanted: Taking
    var changes: [Change] = []
    /// The ids things have here, by their ids there.
    private var ids: [String: String] = [:]
    private var ours: Project { file.project }
    private var theirs: Project { other.project }

    init(file: ProjectFile, other: ProjectFile, wanted: Taking) {
        (self.file, self.other, self.wanted) = (file, other, wanted)
    }

    mutating func take(into list: String?, progress: (Int) throws -> Void) throws {
        takeLanes()
        let new = wanted.tracks.filter { $0.into == nil }
        // first, as a show's sections say which tracks they are
        for track in new {
            ids[track.id] = UUID().uuidString.lowercased()
            for version in versions(of: track.id) { ids[version.id] = UUID().uuidString.lowercased() }
        }
        let rate = takeRate(for: new.map(\.id))
        var last = list.flatMap { ours.all(.item, of: .list, $0).compactMap { $0[.order] }.max() }
        var done = 0
        for track in wanted.tracks {
            guard let their = theirs[track.id], their.kind == .track, !their.isRemoved else {
                throw ProjectError.noSuchTrack
            }
            if let into = track.into {
                guard let own = ours[into], own.kind == .track, !own.isRemoved else { throw ProjectError.noSuchTrack }
                takeParts(of: their.id, into: into, isNew: false)
                continue
            }
            let id = ids[their.id]!
            var made = copy(their)
            // its own might have been removed
            if made.fields["version"] == nil {
                made = made.setting(.version, versions(of: their.id).first.flatMap { ids[$0.id] })
            }
            if let start = their[.startTimecode], rate.ours != rate.theirs {
                let time = Timecode(saved: start, rate: rate.theirs).time + Ticks(rate.ours.ticksPerFrame / 2)
                made = made.setting(.startTimecode, Timecode(at: time, rate: rate.ours).description)
            }
            changes.append(made)
            for version in versions(of: their.id) { changes.append(copy(version)) }
            if versions(of: their.id).isEmpty {
                let version = Change(new: .version).setting(.track, id).setting(.name, "1")
                    .setting(.order, Order.start(0))
                changes += [version, Change(id).setting(.version, version.id)]
            }
            if let list {
                last = Order.between(last, nil)
                changes.append(Change(new: .item).setting(.list, list).setting(.track, id).setting(.order, last))
            }
            if wanted.parts.contains(.stems) { try takeStems(of: their.id, &done, progress) }
            takeParts(of: their.id, into: id, isNew: true)
        }
        try progress(done)
    }

    /// Without its stems, one version is as good as another.
    private func versions(of track: String) -> [Item] {
        let all = theirs.versions(of: track)
        if wanted.parts.contains(.stems) { return all }
        return all.first { $0.id == theirs[track]?[.version] }.map { [$0] } ?? Array(all.prefix(1))
    }

    /// The rates starts are written in, there and here. A project whose first
    /// starts these are takes theirs.
    private mutating func takeRate(for tracks: [String]) -> (theirs: TimecodeRate, ours: TimecodeRate) {
        let rate = theirs.all(.project).first?[.frameRate]
        let about = ours.all(.project).first
        if let own = about?[.frameRate] { return (rate ?? .fps25, own) }
        let isFirst = !ours.all(.track).contains { $0[.startTimecode] != nil }
        guard let rate, let about, isFirst, tracks.contains(where: { theirs[$0]?[.startTimecode] != nil }) else {
            return (rate ?? .fps25, .fps25)
        }
        changes.append(Change(about.id).setting(.frameRate, rate))
        return (rate, rate)
    }

    /// All its fields, with the ids in them as they are here. One that isn't
    /// here is left out.
    private func copy(_ item: Item) -> Change {
        var change = Change(ids[item.id] ?? UUID().uuidString.lowercased(), item.fields.mapValues(\.value))
        change.fields["removed"] = nil
        for name in ["track", "version", "stem", "media", "stemType", "lane", "plays", "pattern"] {
            guard let id = change.fields[name].flatMap({ String(field: $0) }) else { continue }
            change.fields[name] = ids[id].map { .string($0) }
        }
        return change
    }

    // MARK: What the project has

    /// Something the whole project shares: the one that's here already, by id
    /// or by name, or else theirs with the same id.
    private mutating func share(_ item: Item, _ make: (Change) -> Change = { $0 }) {
        guard ids[item.id] == nil else { return }
        if let own = ours[item.id], !own.isRemoved, own.kind == item.kind {
            ids[item.id] = own.id
            return
        }
        let name = item[.name] ?? ""
        let same = ours.all(item.kind!).sorted(by: .order).first {
            ($0[.name] ?? "").localizedCaseInsensitiveCompare(name) == .orderedSame
        }
        ids[item.id] = same?.id ?? item.id
        guard same == nil else { return }
        var change = make(copy(item))
        // it can have been here once
        change.fields["removed"] = .null
        changes.append(change)
    }

    private mutating func shareType(_ id: String?) {
        guard let id, let type = theirs[id], type.kind == .stemType else { return }
        share(type)
    }

    private mutating func takeLanes() {
        var last = ours.all(.lane).compactMap { $0[.order] }.max()
        for lane in theirs.all(.lane).sorted(by: .order) where wanted.lanes.contains(lane.id) {
            shareType(lane[.stemType])
            shareType(lane[.below])
            let below = lane[.below].map { ids[$0] ?? $0 }
            let count = changes.count
            let place = Order.between(last, nil)
            share(lane) { $0.setting(.order, place).setting(.below, below) }
            if changes.count > count { last = place }
        }
    }

    // MARK: What a track has

    private mutating func takeStems(of track: String, _ done: inout Int, _ progress: (Int) throws -> Void) throws {
        for stem in theirs.all(.stem, of: .track, track).sorted(by: .order) {
            shareType(stem[.stemType])
            ids[stem.id] = UUID().uuidString.lowercased()
            changes.append(copy(stem))
        }
        for version in versions(of: track) {
            for clip in theirs.all(.clip, of: .version, version.id).sorted(by: .time) {
                guard ids[clip[.stem] ?? ""] != nil, let media = clip[.media].flatMap({ theirs[$0] }) else { continue }
                if ids[media.id] == nil {
                    try progress(done)
                    ids[media.id] = try take(media, for: theirs[track].map { MediaTrack($0) })
                    done += 1
                }
                changes.append(copy(clip))
            }
        }
    }

    /// Its id here. Two can be the same file.
    private mutating func take(_ media: Item, for track: MediaTrack?) throws -> String {
        let isCopied = media[.sha256] != nil
        let known = ours.all(.media).first {
            guard $0[.sample] == media[.sample], $0[.size] == media[.size], media[.sample] != nil else { return false }
            if case .found = file.find($0) { return !isCopied || $0[.sha256] != nil } else { return false }
        }
        takeWaveforms(of: media)
        if let known { return known.id }
        var fields = copy(media).fields
        let id = UUID().uuidString.lowercased()
        if case .found(let found) = try other.check(media) {
            let made = try isCopied ? file.copyMedia(found, named: media[.name], for: track) : file.linkMedia(found)
            for name in ["sha256", "file", "path"] { fields[name] = made.fields[name] }
        } else if let path = other.linked(media), media[.path]?.hasPrefix("/") == false {
            // missing here too, until it's back
            fields["path"] = .string(file.path(to: path))
        }
        changes.append(Change(id, fields))
        return id
    }

    /// They can be made again, but only by somebody who has the file.
    private func takeWaveforms(of media: Item) {
        guard let sample = media[.sample] else { return }
        let from = other.url.appending(path: "waveforms")
        let to = file.url.appending(path: "waveforms")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: from.path)) ?? []
        for name in names where name.hasPrefix(sample) && name.hasSuffix(".peaks") {
            try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
            // it won't replace one
            try? FileManager.default.copyItem(at: from.appending(path: name), to: to.appending(path: name))
        }
    }

    private mutating func takeParts(of track: String, into id: String, isNew: Bool) {
        let parts: [(Taking.Part, Kind)] = [
            (.markers, .marker), (.markers, .pattern), (.markers, .point), (.sections, .section), (.tempo, .tempo),
            (.lyrics, .lyric),
            (.notes, .note),
        ]
        for (part, kind) in parts where wanted.parts.contains(part) {
            var new = theirs.all(kind, of: .track, track)
            var own = isNew ? [] : ours.all(kind, of: .track, id)
            if kind == .marker || kind == .pattern || kind == .point {
                new = new.filter { ids[$0[.lane] ?? ""] != nil }
                let lanes = Set(wanted.lanes.compactMap { ids[$0] })
                own = own.filter { lanes.contains($0[.lane] ?? "") }
            }
            if new.isEmpty { continue }
            if kind == .pattern {
                // where there's nowhere else to see them
                for lane in Set(new.compactMap { $0[.lane].flatMap { ids[$0] } }).sorted() {
                    guard let own = ours[lane], !own.isRemoved, own[.holds] != .hits,
                        !changes.contains(where: { $0.id == lane })
                    else { continue }
                    changes.append(Change(lane).setting(.holds, .hits))
                }
            }
            // two curves in one lane would be neither of them
            if wanted.replaces || kind == .tempo || kind == .point {
                changes += own.map { .remove($0.id) }
                own = []
            } else if kind == .section {
                changes += TrackSheet.keepNumbers(of: own)
            }
            // first, for those that play them to know which they are here
            if kind == .pattern { new = new.filter { $0[.pattern] == nil } + new.filter { $0[.pattern] != nil } }
            for item in kind == .pattern ? new : new.sorted(by: .time) {
                if kind == .pattern, item[.pattern] == nil { ids[item.id] = UUID().uuidString.lowercased() }
                var made = copy(item)
                made.fields["track"] = .string(id)
                // which track it is, only with that track
                if made.fields["plays"] == nil || made.fields["version"] == nil {
                    made.fields["plays"] = nil
                    made.fields["version"] = nil
                }
                if let same = own.first(where: { isSame($0, made, kind) }) {
                    if kind == .pattern { ids[item.id] = same.id }
                    continue
                }
                changes.append(made)
            }
        }
    }

    /// Whether one that's there is as good as the same.
    private func isSame(_ own: Item, _ new: Change, _ kind: Kind) -> Bool {
        let time = new.fields["time"].flatMap { Ticks(field: $0) }
        guard abs(((own[.time] ?? Ticks(-1)) - (time ?? Ticks(-1))).value) < Ticks.perSecond / 1000 else {
            return false
        }
        // there can only be one at a time
        if kind == .section { return true }
        return ["lane", "name", "text"].allSatisfy {
            (own.fields[$0]?.value ?? .null) == (new.fields[$0] ?? .null)
        }
    }
}
