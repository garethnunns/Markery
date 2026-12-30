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

    /// Long enough to be a whole show: longer than nearly all songs.
    var isShow: Bool { length >= Ticks(seconds: 20 * 60) }

    public init(url: URL, isVideo: Bool, length: Ticks, sampleRate: Int, channels: Int, timecode: [Int] = []) {
        self.timecode = timecode
        self.url = url
        self.isVideo = isVideo
        self.length = length
        self.sampleRate = sampleRate
        self.channels = channels
    }
}

/// What an import would add, worked out from the files' names and folders, to
/// be looked over and changed before it happens.
public struct ImportPlan: Hashable, Sendable {
    public struct Stem: Hashable, Identifiable, Sendable {
        public let id = UUID()
        public var file: MediaFile
        public var name: String
        /// The id of a stem type, or nil for none, as for a full mix.
        public var stemType: String?
        /// Into the project, or linked where it is.
        public var copies: Bool
        public var gain = 1.0
        public var isMuted = false
        public var isSolo = false
        /// As a track has it, or nil for the first two.
        public var output: String?
        /// The track of the song's that it's a new version of.
        public var replaces: String?
        /// Into the stems inside it, once it's in.
        public var splits = false
        /// What it plays of the file, which is all of it unless it says.
        public var mediaStart = Ticks(0)
        public var length: Ticks?
        public var time = Ticks(0)
        public var channels: [Int]?
        public var side: MediaPart.Side?

        public init(
            file: MediaFile, name: String, stemType: String?, copies: Bool, gain: Double = 1, isMuted: Bool = false,
            isSolo: Bool = false, output: String? = nil
        ) {
            (self.file, self.name, self.stemType, self.copies) = (file, name, stemType, copies)
            (self.gain, self.isMuted, self.isSolo, self.output) = (gain, isMuted, isSolo, output)
        }
    }

    public struct Song: Hashable, Identifiable, Sendable {
        public let id = UUID()
        public var name: String
        /// A song that's already in the project, to add the stems to.
        public var existing: String?
        public var stems: [Stem]
        /// Markers and the like, from another program.
        public var sheet: SongSheet?
        /// Which of what's in it to take.
        public var parts: Set<SongSheet.Part> = []
        /// Takes away the song's own first.
        public var replaces = false
        /// Its own tracks to mute, as what's added plays instead.
        public var mutes: [String] = []
        /// A new one to make of a song that's there.
        public var version: Version?
        /// Which of its versions to add stems to, if not the one in use.
        public var into: String?
        /// It's a recording of a whole show.
        public var isShow = false
        /// Its lyrics are to be found, once it's in and split if it's to be.
        public var transcribes = false

        init(name: String, existing: String?, stems: [Stem], sheet: SongSheet? = nil) {
            (self.name, self.existing, self.stems, self.sheet) = (name, existing, stems, sheet)
        }

        /// The stem that could be the whole song: its only one, or the only
        /// one of no type.
        public var whole: Stem? {
            let plain = stems.filter { $0.stemType == nil }
            let stem = stems.count == 1 ? stems[0] : plain.count == 1 ? plain[0] : nil
            return stem.flatMap { $0.stemType == StemType.timecode.id || $0.file.isVideo ? nil : $0 }
        }

        /// Whether that one is to be split.
        public var splits: Bool {
            get { whole?.splits ?? false }
            set {
                guard let place = stems.firstIndex(where: { $0.id == whole?.id }) else { return }
                stems[place].splits = newValue
            }
        }

        /// Stems for a song that's there already.
        public init(existing: String, stems: [Stem]) { self.init(name: "", existing: existing, stems: stems) }
    }

    public var songs: [Song]
    /// The project's own stem types, to look for in names.
    private var own: [StemType] = []
    /// What undoing it is called, if not what it would be.
    public var label: String?

    public init(songs: [Song], label: String? = nil) { (self.songs, self.label) = (songs, label) }

    /// A song from another program. `files` are those of its stems that can be
    /// read.
    public init(sheet: SongSheet, files: [MediaFile], into existing: Item?, own: [StemType] = []) {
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
            // a stereo file that's all to one side is only turned that way
            made.side = file.channels == 1 || stem.fileChannels?.count == 1 ? stem.side : nil
            // to the end of the file, unless it stops before that
            let rest = file.length - stem.mediaStart
            if stem.length > Ticks(0), stem.length < rest - Ticks(seconds: 0.02) { made.length = stem.length }
            return made
        }
        var song = Song(name: sheet.name, existing: existing?.id, stems: stems, sheet: sheet)
        // A song that's there keeps its own start, and its grid if it has one.
        song.parts = sheet.parts
        if existing != nil { song.parts.formIntersection([.markers, .sections]) }
        song.isShow = existing == nil && !files.isEmpty && files.allSatisfy(\.isShow)
        songs = [song]
    }

    /// Folders that say what's in them, rather than which song it is.
    private static let plain: Set = [
        "stems", "stem", "audio", "audio files", "wav", "wavs", "mp3", "bounces", "bounce", "multitracks", "multitrack",
        "tracks", "mix", "mixes", "media", "files", "video", "videos",
    ]

    /// Files in one folder are one song's stems if most of them are named
    /// after an instrument. Otherwise each is a song.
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
        songs = folders.flatMap { folder in
            let files = folder.files.sorted {
                $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
            let song = Self.song(files, named: Self.tidy(folder.url.lastPathComponent), own)
            let known = song.stems.count { $0.stemType != nil }
            // a camera and a desk's recording of the same show
            if files.allSatisfy(\.isShow) { return [song] }
            return files.count > 1 && known * 2 >= files.count ? [song] : files.map(Self.song)
        }
    }

    /// Makes all the files one song's stems, for when they were taken for a
    /// song each.
    public mutating func join() {
        guard let first = songs.first else { return }
        let copies = Dictionary(songs.flatMap(\.stems).map { ($0.file, $0.copies) }) { first, _ in first }
        var song = Self.song(songs.flatMap { $0.stems.map(\.file) }, named: first.name, own)
        song.existing = first.existing
        for index in song.stems.indices { song.stems[index].copies = copies[song.stems[index].file] ?? true }
        song.isShow = first.isShow
        songs = [song]
    }

    /// Makes a song's stems a song each, for the opposite.
    public mutating func split(_ id: Song.ID) {
        guard let place = songs.firstIndex(where: { $0.id == id }) else { return }
        let parts = songs[place].stems.map { stem in
            var song = Self.song(stem.file)
            song.stems[0].copies = stem.copies
            return song
        }
        songs.replaceSubrange(place...place, with: parts)
    }

    private static func song(_ files: [MediaFile], named name: String, _ types: [StemType]) -> Song {
        let own = withoutShared(files.map { $0.url.deletingPathExtension().lastPathComponent })
        let sides = sides(of: files)
        let stems = zip(files, own).enumerated().flatMap { place, file in
            self.stems(file.0, named: tidy(file.1), StemType.guess(from: file.1, own: types)?.id, sides[place])
        }
        var song = Song(name: name, existing: nil, stems: stems)
        song.isShow = files.allSatisfy(\.isShow)
        return song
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

    private static func song(_ file: MediaFile) -> Song {
        let name = tidy(file.url.deletingPathExtension().lastPathComponent)
        var song = Song(name: name, existing: nil, stems: stems(file, named: name, nil))
        song.isShow = file.isShow
        return song
    }

    /// Takes off what all the names start with, which is the song's:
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
    fileprivate func clip(of media: String, on track: String, in version: String) -> Change {
        Change(new: .clip).setting(.track, track).setting(.version, version).setting(.media, media)
            .setting(.time, time).setting(.mediaStart, mediaStart == Ticks(0) ? nil : mediaStart)
            .setting(.length, length).setting(.fileChannels, channels)
    }
}

extension ProjectFile {
    /// Does an import, as one edit. Copying comes first and can take a while:
    /// `progress` is told how many files are done and can throw to stop it, and
    /// then nothing has been added to the project. New songs go at the end of
    /// `list`, if there is one.
    @discardableResult public func perform(
        _ plan: ImportPlan, into list: String? = nil, progress: (Int) throws -> Void = { _ in }
    ) throws -> Edit? {
        var changes: [Change] = []
        var added: [MediaFile: String] = [:]
        var done = 0
        var last = list.flatMap { project.all(.item, of: .list, $0).compactMap { $0[.order] }.max() }

        var lanes: [String: String] = [:]

        for song in plan.songs where !song.stems.isEmpty || song.sheet != nil {
            let id: String
            let version: String
            if let existing = song.existing {
                guard let found = project[existing], found.kind == .song, let current = found[.version] else {
                    throw ProjectError.noSuchSong
                }
                id = existing
                if let wanted = song.version {
                    let last = project.versions(of: id).compactMap { $0[.order] }.max()
                    let new = Change(new: .version).setting(.song, id).setting(.name, wanted.name)
                        .setting(.order, Order.between(last, nil))
                    version = new.id
                    changes += [new, Change(id).setting(.version, version)]
                    let replaced = Set(song.stems.compactMap(\.replaces))
                    let from = song.into ?? current
                    for clip in project.all(.clip, of: .version, from) where wanted.keepsOthers {
                        guard let track = clip[.track], !replaced.contains(track), project[track]?.isRemoved == false
                        else { continue }
                        changes.append(
                            Change(new: .clip).setting(.track, track).setting(.version, version)
                                .setting(.media, clip[.media]).setting(.time, clip[.time])
                                .setting(.mediaStart, clip[.mediaStart]).setting(.length, clip[.length])
                                .setting(.fileChannels, clip[.fileChannels]))
                    }
                } else {
                    version = song.into ?? current
                }
            } else {
                let new = Change(new: .song)
                let first = Change(new: .version).setting(.song, new.id).setting(.name, "1")
                    .setting(.order, Order.start(0))
                changes += [
                    new.setting(.name, song.name).setting(.version, first.id).setting(.show, song.isShow ? true : nil),
                    first,
                ]
                (id, version) = (new.id, first.id)
                if let list {
                    last = Order.between(last, nil)
                    changes.append(
                        Change(new: .item).setting(.list, list).setting(.song, id).setting(.order, last))
                }
            }

            var order = project.all(.track, of: .song, id).compactMap { $0[.order] }.max()
            for stem in song.stems {
                try progress(done)
                let media: String
                if let known = added[stem.file] {
                    media = known
                } else {
                    let change = try add(stem.file, copies: stem.copies)
                    if !change.fields.isEmpty { changes.append(change) }
                    media = change.id
                    added[stem.file] = media
                }
                done += 1
                if song.version != nil, let track = stem.replaces {
                    changes.append(stem.clip(of: media, on: track, in: version))
                    continue
                }
                if let type = stem.stemType, project[type] == nil,
                    let known = StemType.all.first(where: { $0.id == type })
                {
                    changes.append(known.change)
                }
                order = Order.between(order, nil)
                let track = Change(new: .track).setting(.song, id).setting(.name, stem.name).setting(.order, order)
                    .setting(.stemType, stem.stemType)
                    // nobody wants to hear timecode
                    .setting(.muted, stem.isMuted || stem.stemType == StemType.timecode.id ? true : nil)
                    .setting(.solo, stem.isSolo ? true : nil).setting(.gain, stem.gain == 1 ? nil : stem.gain)
                    .setting(.output, stem.output).setting(.side, stem.side)
                changes.append(track)
                changes.append(stem.clip(of: media, on: track.id, in: version))
            }
            changes += song.mutes.map { Change($0).setting(.muted, true).setting(.solo, nil) }
            if let sheet = song.sheet {
                changes += sheet.changes(
                    for: id, in: project, taking: song.parts, replacing: song.replaces, lanes: &lanes)
            }
        }
        try progress(done)
        let new = plan.songs.filter { $0.existing == nil }
        let label =
            switch (new.count, plan.songs.count) {
            case (0, _) where done == 0: "Import markers"
            case (0, 1) where plan.songs[0].version != nil: "Add version \(plan.songs[0].version!.name)"
            case (0, _): done == 1 ? "Add stem" : "Add \(done) stems"
            case (1, 1): "Import \(new[0].name)"
            default: "Import \(new.count) songs"
            }
        return try perform(plan.label ?? label, changes)
    }

    /// The change that adds a file, with no fields if the project has it.
    private func add(_ file: MediaFile, copies: Bool) throws -> Change {
        let sample = try Self.sample(of: file.url)
        let size = try Self.size(of: file.url)
        let known = project.all(.media).first { $0[.sample] == sample && $0[.size] == size && isFound($0) }
        if let known, !copies || known[.sha256] != nil { return Change(known.id) }
        return try (copies ? copyMedia(file.url) : linkMedia(file.url)).setting(.length, file.length)
            .setting(.sampleRate, file.sampleRate).setting(.channels, file.channels)
    }

    private func isFound(_ media: Item) -> Bool {
        if case .found = find(media) { true } else { false }
    }
}
