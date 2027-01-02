import Foundation

/// A sound or video file that could be imported, and what's known of it.
public struct MediaFile: Hashable, Sendable {
    public var url: URL
    public var isVideo: Bool
    public var length: Ticks
    public var sampleRate: Int
    public var channels: Int
    /// The channels with timecode on, from 1. Recorders put it beside the sound.
    public var timecode: [Int]
    /// The timecode at its start, if it says.
    public var start: Start?

    public struct Start: Hashable, Sendable {
        public enum Source: Sendable { case ltc, video, file }
        public var time: Ticks
        /// A sound file only has a time.
        public var rate: TimecodeRate?
        public var source: Source

        public init(time: Ticks, rate: TimecodeRate?, source: Source) {
            (self.time, self.rate, self.source) = (time, rate, source)
        }
    }

    /// Long enough to be a whole show: longer than nearly all tracks.
    var isShow: Bool { length >= Ticks(seconds: 20 * 60) }

    public init(
        url: URL, isVideo: Bool, length: Ticks, sampleRate: Int, channels: Int, timecode: [Int] = [],
        start: Start? = nil
    ) {
        self.start = start
        self.timecode = timecode
        self.url = url
        self.isVideo = isVideo
        self.length = length
        self.sampleRate = sampleRate
        self.channels = channels
    }
}

/// How many lines a smaller copy of a video has, at most.
public enum VideoSize: Int, CaseIterable, Sendable {
    case large = 1080
    case small = 720

    public var name: String { "\(rawValue)p" }
}

/// What an import would add, worked out from the files' names and folders, to
/// be looked over and changed before it happens.
public struct ImportPlan: Hashable, Sendable {
    public struct Stem: Hashable, Identifiable, Sendable {
        public let id = UUID()
        public var file: MediaFile
        public var name: String
        /// The id of a stem type, or nil for none.
        public var stemType: String?
        /// Into the project, or linked where it is.
        public var copies: Bool
        /// For a video that's linked, until there's a smaller copy to use instead.
        public var smaller: VideoSize?
        public var gain = 1.0
        /// See `Field.trim`.
        public var trim: Double?
        public var isMuted = false
        public var isSolo = false
        /// As a stem has it, or nil for the first two.
        public var output: String?
        /// The stem of the track's that it's a new version of.
        public var replaces: String?
        /// Into the stems inside it, once it's in.
        public var splits = false
        /// What it plays of the file, which is all of it unless it says.
        public var mediaStart = Ticks(0)
        public var length: Ticks?
        public var time = Ticks(0)
        public var channels: [Int]?
        /// Whether they are mixed to one.
        public var isMono = false
        public var side: MediaPart.Side?

        public var part: MediaPart {
            MediaPart(
                file.url, start: mediaStart, length: length, time: time, side: side, channels: channels,
                isMono: isMono)
        }

        public init(
            file: MediaFile, name: String, stemType: String?, copies: Bool, gain: Double = 1, isMuted: Bool = false,
            isSolo: Bool = false, output: String? = nil
        ) {
            (self.file, self.name, self.stemType, self.copies) = (file, name, stemType, copies)
            (self.gain, self.isMuted, self.isSolo, self.output) = (gain, isMuted, isSolo, output)
        }
    }

    public struct Track: Hashable, Identifiable, Sendable {
        public let id = UUID()
        public var name: String
        /// A track that's already in the project, to add the stems to.
        public var existing: String?
        public var stems: [Stem]
        /// Markers and the like, from another program.
        public var sheet: TrackSheet?
        /// Which of what's in it to take.
        public var parts: Set<TrackSheet.Part> = []
        /// Takes away the track's own first.
        public var replaces = false
        /// Its own stems to mute, as what's added plays instead.
        public var mutes: [String] = []
        /// A new one to make of a track that's there.
        public var version: Version?
        /// Which of its versions to add stems to, if not the one in use.
        public var into: String?
        /// It's a recording of a whole show.
        public var isShow = false
        /// The timecode it starts at, as it's typed. Empty leaves it alone.
        public var start = ""
        /// Its lyrics are to be found, once it's in and split if it's to be.
        public var transcribes = false

        init(name: String, existing: String?, stems: [Stem], sheet: TrackSheet? = nil) {
            (self.name, self.existing, self.stems, self.sheet) = (name, existing, stems, sheet)
        }

        /// The stem that could be the whole track: its only one, or the only
        /// one that isn't an instrument.
        public var whole: Stem? {
            let plain = stems.filter { $0.stemType == StemType.main.id }
            let stem = stems.count == 1 ? stems[0] : plain.count == 1 ? plain[0] : nil
            return stem.flatMap { $0.stemType == StemType.timecode.id || $0.file.isVideo ? nil : $0 }
        }

        /// What's heard of it: all of the music where there's a file of that,
        /// or else the stems, which are only that together.
        public var heard: [[Stem]] {
            let sound = stems.filter { $0.stemType != StemType.timecode.id && !$0.isMuted }
            let main = sound.filter { $0.stemType == StemType.main.id }
            guard !main.isEmpty else { return sound.isEmpty ? [] : [sound] }
            // the two sides of one, or several that aren't played together
            return Dictionary(grouping: main) { $0.side == nil ? $0.id.uuidString : "sides" }.map(\.value)
        }

        /// What its files say it starts at. LTC is there on purpose, so it
        /// comes before a camera's clock, and that before a sound file's.
        public var found: MediaFile.Start? {
            let starts = stems.compactMap(\.file.start)
            return [.ltc, .video, .file].lazy.compactMap { source in starts.first { $0.source == source } }.first
        }

        /// Whether another program says where it starts, to be taken or not.
        public var isToldStart: Bool { sheet?.parts.contains(.start) == true }

        /// Calls a stem that's no instrument Main, if it's the only sound there
        /// is or its name says so.
        mutating func nameMain(isAlone: Bool) {
            let sound = stems.indices.filter {
                stems[$0].stemType != StemType.timecode.id && !stems[$0].file.isVideo && stems[$0].replaces == nil
            }
            for place in sound where !StemType.isInstrument(stems[place].stemType) {
                let isMain = isAlone && sound.count == 1 || StemType.isMain(stems[place].name)
                stems[place].stemType = isMain ? StemType.main.id : nil
            }
        }

        /// Whether that one is to be split.
        public var splits: Bool {
            get { whole?.splits ?? false }
            set {
                guard let place = stems.firstIndex(where: { $0.id == whole?.id }) else { return }
                stems[place].splits = newValue
            }
        }

        /// Stems for a track that's there already.
        public init(existing: String, stems: [Stem]) { self.init(name: "", existing: existing, stems: stems) }
    }

    public var tracks: [Track]
    /// Whether each track is to be trimmed to its loudest moment.
    public var normalises = false
    /// The project's own stem types, to look for in names.
    private var own: [StemType] = []
    /// What undoing it is called, if not what it would be.
    public var label: String?

    /// The project's frame rate, or nil if it hasn't one yet.
    private var rate: TimecodeRate?

    /// What the starts are written in.
    public var frameRate: TimecodeRate {
        rate ?? tracks.lazy.compactMap { $0.isToldStart ? $0.sheet?.rate : $0.found?.rate }.first ?? .fps25
    }

    /// Fills in where each track starts: what it has already, or else what its
    /// files say.
    public mutating func fillStarts(in project: Project) {
        rate = project.all(.project).first?[.frameRate]
        for place in tracks.indices {
            tracks[place].start = start(of: tracks[place], own: tracks[place].existing.flatMap { project[$0] })
        }
    }

    public func start(of track: Track, own: Item? = nil) -> String {
        if let own = own?[.startTimecode] { return Timecode(saved: own, rate: frameRate).description }
        guard !track.isToldStart, let found = track.found else { return "" }
        return Timecode(at: found.time + Ticks(frameRate.ticksPerFrame / 2), rate: frameRate).description
    }

    /// A start as it's typed, or nil if it isn't one.
    public func timecode(_ text: String) -> Timecode? {
        Timecode(text.trimmingCharacters(in: .whitespaces), rate: frameRate)
    }

    public init(tracks: [Track], label: String? = nil) { (self.tracks, self.label) = (tracks, label) }

    /// A track from another program. `files` are those of its stems that can be
    /// read.
    public init(sheet: TrackSheet, files: [MediaFile], into existing: Item?, own: [StemType] = []) {
        let known = Dictionary(files.map { ($0.url.standardizedFileURL, $0) }) { first, _ in first }
        let stems = sheet.stems.compactMap { stem -> Stem? in
            guard let file = known[stem.url.standardizedFileURL] else { return nil }
            var made = Stem(
                file: file, name: stem.name,
                // a channel of timecode says so whatever it's called
                stemType: !file.timecode.isEmpty && file.timecode.count >= max(1, file.channels)
                    ? StemType.timecode.id : StemType.guess(from: stem.name, own: own)?.id,
                copies: !file.isVideo && !file.isShow, gain: stem.gain, isMuted: stem.isMuted, isSolo: stem.isSolo)
            (made.mediaStart, made.time, made.channels) = (stem.mediaStart, stem.time, stem.fileChannels)
            made.isMono = stem.isMono
            // a stereo file that's all to one side is only turned that way
            made.side = file.channels == 1 || stem.fileChannels?.count == 1 ? stem.side : nil
            // to the end of the file, unless it stops before that
            let rest = file.length - stem.mediaStart
            if stem.length > Ticks(0), stem.length < rest - Ticks(seconds: 0.02) { made.length = stem.length }
            return made
        }
        var track = Track(name: sheet.name, existing: existing?.id, stems: stems, sheet: sheet)
        // A track that's there keeps its own start, and its grid if it has one.
        track.parts = sheet.parts
        if existing != nil { track.parts.formIntersection([.markers, .sections, .lyrics]) }
        if existing == nil { track.nameMain(isAlone: true) }
        track.isShow = existing == nil && !files.isEmpty && files.allSatisfy(\.isShow)
        tracks = [track]
    }

    /// Folders that say what's in them, rather than which track it is.
    private static let plain: Set = [
        "stems", "stem", "audio", "audio files", "wav", "wavs", "mp3", "bounces", "bounce", "multitracks", "multitrack",
        "tracks", "mix", "mixes", "media", "files", "video", "videos",
    ]

    /// Files in one folder are one track's stems if most of them are named
    /// after an instrument. Otherwise each is a track.
    public init(files: [MediaFile], own: [StemType] = []) {
        self.own = own
        var folders: [(url: URL, files: [MediaFile])] = []
        for file in files {
            var folder = file.url.standardizedFileURL.deletingLastPathComponent()
            while Self.plain.contains(folder.lastPathComponent.lowercased()) { folder.deleteLastPathComponent() }
            if let place = folders.firstIndex(where: { $0.url == folder }) {
                folders[place].files.append(file)
            } else {
                folders.append((folder, [file]))
            }
        }
        tracks = folders.flatMap { folder in
            let files = folder.files.sorted {
                $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
            let track = Self.track(files, named: Self.tidy(folder.url.lastPathComponent), own)
            var known = track.stems.count { $0.stemType != nil && $0.stemType != StemType.main.id }
            // only one, as an album can have an instrumental of each track
            if track.stems.count(where: { StemType.isInstrumental($0.name) }) == 1 { known += 1 }
            // a camera and a desk's recording of the same show
            if files.allSatisfy(\.isShow) { return [track] }
            return files.count > 1 && known * 2 >= files.count ? [track] : files.map(Self.track)
        }
    }

    /// Makes all the files one track's stems, for when they were taken for a
    /// track each.
    public mutating func join() {
        guard let first = tracks.first else { return }
        let kept = Dictionary(tracks.flatMap(\.stems).map { ($0.file, $0) }) { first, _ in first }
        var track = Self.track(tracks.flatMap { $0.stems.map(\.file) }, named: first.name, own)
        track.existing = first.existing
        for index in track.stems.indices {
            guard let was = kept[track.stems[index].file] else { continue }
            (track.stems[index].copies, track.stems[index].smaller) = (was.copies, was.smaller)
        }
        track.isShow = first.isShow
        track.start = first.start
        tracks = [track]
        if track.start.isEmpty { tracks[0].start = start(of: track) }
    }

    /// Makes a track's stems a track each, for the opposite.
    public mutating func split(_ id: Track.ID) {
        guard let place = tracks.firstIndex(where: { $0.id == id }) else { return }
        let parts = tracks[place].stems.map { stem in
            var track = Self.track(stem.file)
            (track.stems[0].copies, track.stems[0].smaller) = (stem.copies, stem.smaller)
            track.start = start(of: track)
            return track
        }
        tracks.replaceSubrange(place...place, with: parts)
    }

    private static func track(_ files: [MediaFile], named name: String, _ types: [StemType]) -> Track {
        let own = withoutShared(files.map(Self.name))
        let sides = sides(of: files)
        let stems = zip(files, own).enumerated().flatMap { place, file in
            self.stems(file.0, named: tidy(file.1), StemType.guess(from: file.1, own: types)?.id, sides[place])
        }
        var track = Track(name: name, existing: nil, stems: stems)
        track.isShow = files.allSatisfy(\.isShow)
        track.nameMain(isAlone: true)
        return track
    }

    /// A file's stem, or two for one with timecode beside the sound.
    private static func stems(
        _ file: MediaFile, named name: String, _ type: String?, _ side: MediaPart.Side? = nil
    ) -> [Stem] {
        var stem = Stem(file: file, name: name, stemType: type, copies: !file.isVideo && !file.isShow)
        stem.side = side
        let sound = (1...max(1, file.channels)).filter { !file.timecode.contains($0) }
        guard !file.timecode.isEmpty else { return [stem] }
        // for a picture with only timecode there's still the picture
        if sound.isEmpty, !file.isVideo {
            stem.stemType = StemType.timecode.id
            return [stem]
        }
        var timecode = Stem(file: file, name: "Timecode", stemType: StemType.timecode.id, copies: stem.copies)
        timecode.channels = [file.timecode[0]]
        if stem.stemType == StemType.timecode.id { stem.stemType = nil }
        if !sound.isEmpty { stem.channels = Array(sound.prefix(2)) }
        stem.isMuted = sound.isEmpty
        return [stem, timecode]
    }

    /// Two files of one channel whose names only differ by L and R are the two
    /// sides of a pair.
    static func sides(of files: [MediaFile]) -> [MediaPart.Side?] {
        let names: [(words: [String], side: MediaPart.Side)?] = files.map { file in
            guard file.channels == 1 else { return nil }
            let words = file.url.deletingPathExtension().lastPathComponent.lowercased()
                .split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { Int($0) == nil }
            let sides = words.filter { ["l", "r", "left", "right"].contains($0) }
            guard sides.count == 1 else { return nil }
            return (words.filter { $0 != sides[0] }, sides[0].hasPrefix("l") ? .left : .right)
        }
        return names.map { name in
            guard let name else { return nil }
            let same = names.compactMap { $0 }.filter { $0.words == name.words }
            return same.count == 2 && same[0].side != same[1].side ? name.side : nil
        }
    }

    private static func track(_ file: MediaFile) -> Track {
        let name = tidy(Self.name(of: file))
        var track = Track(name: name, existing: nil, stems: stems(file, named: name, nil))
        track.isShow = file.isShow
        track.nameMain(isAlone: true)
        return track
    }

    /// A file's name without its extension or, for one with timecode beside the
    /// sound, what that says: "Lanterns L, LTC 25 01 R" is Lanterns.
    static func name(of file: MediaFile) -> String {
        let name = file.url.deletingPathExtension().lastPathComponent
        guard !file.timecode.isEmpty, file.timecode.count < file.channels,
            let words = name.firstMatch(
                of:
                    /(?i)(?:[^a-z0-9]+(?:l|r|left|right|ch(?:annel)? ?\d))?[^a-z0-9]+(?:ltc|smpte|timecode|tc)(?![a-z]).*$/
            )
        else { return name }
        return words.range.lowerBound > name.startIndex ? String(name[..<words.range.lowerBound]) : name
    }

    /// Takes off what all the names start with, which is the track's:
    /// "Lanterns - Kick" and "Lanterns - Bass" are Kick and Bass.
    static func withoutShared(_ names: [String]) -> [String] {
        guard names.count > 1, let first = names.first else { return names }
        var shared = names.dropFirst().reduce(first) { $0.commonPrefix(with: $1) }
        // only up to the end of a word, so Kick and Keys keep their Ks
        while let last = shared.last, last.isLetter || last.isNumber { shared.removeLast() }
        guard names.allSatisfy({ $0.count > shared.count }) else { return names }
        return names.map { String($0.dropFirst(shared.count)) }
    }

    /// "01_Paper_Lanterns" is Paper Lanterns, but "1979" and "24 Hours" are
    /// left alone.
    static func tidy(_ name: String) -> String {
        var tidied = name.replacing("_", with: " ")
        if let number = tidied.prefixMatch(of: /\s*(0\d+|\d{1,3}\s*[-.])\s*/), number.range.upperBound < tidied.endIndex
        {
            tidied.removeSubrange(number.range)
        }
        tidied = tidied.split(separator: " ").joined(separator: " ").trimmingCharacters(in: .init(charactersIn: " -"))
        return tidied.isEmpty ? name : tidied
    }
}

extension ImportPlan.Stem {
    fileprivate func clip(of media: String, on stem: String, in version: String) -> Change {
        Change(new: .clip).setting(.stem, stem).setting(.version, version).setting(.media, media)
            .setting(.time, time).setting(.mediaStart, mediaStart == Ticks(0) ? nil : mediaStart)
            .setting(.length, length).setting(.fileChannels, channels).setting(.mono, isMono ? true : nil)
            .setting(.trim, trim)
    }
}

extension ProjectFile {
    /// Does an import, as one edit. Copying comes first and can take a while:
    /// `progress` is told how many files are done and can throw to stop it, and
    /// then nothing has been added to the project. New tracks go at the end of
    /// `list`, if there is one.
    @discardableResult public func perform(
        _ plan: ImportPlan, into list: String? = nil, progress: (Int) throws -> Void = { _ in }
    ) throws -> Edit? {
        var changes: [Change] = []
        var added: [MediaFile: String] = [:]
        var done = 0
        var ends: [String: String] = [:]
        func put(_ track: String, in list: String) {
            let last = ends[list] ?? project.all(.item, of: .list, list).compactMap { $0[.order] }.max()
            ends[list] = Order.between(last, nil)
            changes.append(
                Change(new: .item).setting(.list, list).setting(.track, track).setting(.order, ends[list]))
        }
        /// The one a sheet says it's in, made if it isn't there.
        var lastList = project.all(.list).compactMap { $0[.order] }.max()
        var lists: [TrackSheet.List: String] = [:]
        let placed = Set(project.all(.item).map { [$0[.list], $0[.track]] })
        func found(_ wanted: TrackSheet.List) -> String {
            if let known = lists[wanted] { return known }
            let all = project.all(.list).sorted(by: .order)
            let known =
                all.first { $0[.source] == wanted.source }
                ?? all.first { $0[.source] == nil && $0[.name] == wanted.name }
            if let known {
                lists[wanted] = known.id
                return known.id
            }
            lastList = Order.between(lastList, nil)
            let new = Change(new: .list).setting(.name, wanted.name).setting(.source, wanted.source)
                .setting(.order, lastList)
            changes.append(new)
            lists[wanted] = new.id
            return new.id
        }

        var lanes: [String: String] = [:]
        // a sheet that says where it starts sets it too
        var setsRate = plan.tracks.contains { $0.parts.contains(.start) && $0.sheet?.rate != nil }

        let apart = project.apart(Set(plan.tracks.compactMap { $0.sheet == nil ? nil : $0.existing }))
        for track in plan.tracks where !track.stems.isEmpty || track.sheet != nil {
            let id: String
            let version: String
            if let existing = track.existing {
                guard let found = project[existing], found.kind == .track, let current = found[.version] else {
                    throw ProjectError.noSuchTrack
                }
                id = existing
                if let wanted = track.version {
                    let last = project.versions(of: id).compactMap { $0[.order] }.max()
                    let new = Change(new: .version).setting(.track, id).setting(.name, wanted.name)
                        .setting(.order, Order.between(last, nil))
                    version = new.id
                    changes += [new, Change(id).setting(.version, version)]
                    let replaced = Set(track.stems.compactMap(\.replaces))
                    let from = track.into ?? current
                    for clip in project.all(.clip, of: .version, from) where wanted.keepsOthers {
                        guard let stem = clip[.stem], !replaced.contains(stem), project[stem]?.isRemoved == false
                        else { continue }
                        changes.append(
                            Change(new: .clip).setting(.stem, stem).setting(.version, version)
                                .setting(.media, clip[.media]).setting(.time, clip[.time])
                                .setting(.mediaStart, clip[.mediaStart]).setting(.length, clip[.length])
                                .setting(.fileChannels, clip[.fileChannels]).setting(.mono, clip[.mono])
                                .setting(.trim, clip[.trim]))
                    }
                } else {
                    version = track.into ?? current
                }
            } else {
                let new = Change(new: .track)
                let first = Change(new: .version).setting(.track, new.id).setting(.name, "1")
                    .setting(.order, Order.start(0))
                changes += [
                    new.setting(.name, track.name).setting(.version, first.id).setting(
                        .show, track.isShow ? true : nil),
                    first,
                ]
                (id, version) = (new.id, first.id)
                if track.sheet?.list == nil, let list { put(id, in: list) }
            }
            if let wanted = track.sheet?.list {
                let list = found(wanted)
                if !placed.contains([list, id]) { put(id, in: list) }
            }

            if let start = plan.timecode(track.start)?.description, start != project[id]?[.startTimecode] {
                changes.append(Change(id).setting(.startTimecode, start))
                if let about = project.all(.project).first, about[.frameRate] == nil, !setsRate {
                    changes.append(Change(about.id).setting(.frameRate, plan.frameRate))
                    setsRate = true
                }
            }

            var order = project.all(.stem, of: .track, id).compactMap { $0[.order] }.max()
            for stem in track.stems {
                try progress(done)
                let media: String
                if let known = added[stem.file] {
                    media = known
                } else {
                    let there = track.existing.flatMap { project[$0] }.map { MediaTrack($0) }
                    let change = try add(
                        stem.file, copies: stem.copies, for: there ?? MediaTrack(name: track.name, isShow: track.isShow)
                    )
                    if !change.fields.isEmpty { changes.append(change) }
                    media = change.id
                    added[stem.file] = media
                }
                done += 1
                if track.version != nil, let old = stem.replaces {
                    changes.append(stem.clip(of: media, on: old, in: version))
                    continue
                }
                if let type = stem.stemType, project[type] == nil,
                    let known = StemType.all.first(where: { $0.id == type })
                {
                    changes.append(known.change)
                }
                order = Order.between(order, nil)
                let made = Change(new: .stem).setting(.track, id).setting(.name, stem.name).setting(.order, order)
                    .setting(.stemType, stem.stemType)
                    .setting(.muted, stem.isMuted ? true : nil)
                    .setting(.solo, stem.isSolo ? true : nil).setting(.gain, stem.gain == 1 ? nil : stem.gain)
                    .setting(.output, stem.output).setting(.side, stem.side)
                changes.append(made)
                changes.append(stem.clip(of: media, on: made.id, in: version))
            }
            changes += track.mutes.map { Change($0).setting(.muted, true).setting(.solo, nil) }
            if let sheet = track.sheet {
                changes += sheet.changes(
                    for: id, in: apart[id] ?? project, taking: track.parts, replacing: track.replaces, lanes: &lanes)
            }
        }
        try progress(done)
        let new = plan.tracks.filter { $0.existing == nil }
        let label =
            switch (new.count, plan.tracks.count) {
            case (0, _) where done == 0: "Import markers"
            case (0, 1) where plan.tracks[0].version != nil: "Add version \(plan.tracks[0].version!.name)"
            case (0, _): done == 1 ? "Add stem" : "Add \(done) stems"
            case (1, 1): "Import \(new[0].name)"
            default: "Import \(new.count) tracks"
            }
        return try perform(plan.label ?? label, changes)
    }

    /// The change that adds a file, with no fields if the project has it.
    private func add(_ file: MediaFile, copies: Bool, for track: MediaTrack) throws -> Change {
        let sample = try Self.sample(of: file.url)
        let size = try Self.size(of: file.url)
        let known = project.all(.media).first { $0[.sample] == sample && $0[.size] == size && isFound($0) }
        if let known, !copies || known[.sha256] != nil { return Change(known.id) }
        return try (copies ? copyMedia(file.url, for: track) : linkMedia(file.url)).setting(.length, file.length)
            .setting(.sampleRate, file.sampleRate).setting(.channels, file.channels)
    }

    private func isFound(_ media: Item) -> Bool {
        if case .found = find(media) { true } else { false }
    }
}
