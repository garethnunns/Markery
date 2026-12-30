import MarkeryEngine
import MarkeryModel
import SwiftUI

/// Recordings of whole shows, and the songs that play their parts of them.
extension Document {
    var isShow: Bool { song?[.show] == true }

    /// Songs that aren't shows, by name.
    var plainSongs: [Item] { project.all(.song).filter { $0[.show] != true }.sorted(by: .name) }

    func song(named name: String) -> Item? {
        plainSongs.first { ($0[.name] ?? "").localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    func setShow(_ isShow: Bool, _ song: Item) {
        edit(
            isShow ? "Make \(song[.name] ?? "track") a show record" : "Make \(song[.name] ?? "show") a track",
            [Change(song.id).setting(.show, isShow ? true : nil)])
    }

    // MARK: Going between them

    /// What a section of a show plays, if it's there.
    func song(playedIn section: SongSection) -> Item? {
        section.item[.plays].flatMap { project[$0] }.flatMap { $0.isRemoved ? nil : $0 }
    }

    /// The version that's playing if it's from a show, or else the last of the
    /// song's that is.
    private var versionFromShow: (version: String, show: Item)? {
        guard let song, !isShow else { return nil }
        let heard = version(of: song)
        let all = [heard] + project.versions(of: song.id).reversed().map(\.id)
        return all.lazy.compactMap { id in self.project.show(of: id).map { (id, $0.show) } }.first
    }

    /// Where the other one is, to say in a menu.
    var otherSide: String? {
        if isShow { return section(at: transport.position).flatMap(song(playedIn:))?[.name] }
        return versionFromShow?.show[.name]
    }

    /// From a show to the song the playhead's in, or from a song to the show
    /// it's from: to the same moment of the recording, still playing if it was.
    func goBetweenShowAndSong() {
        if isShow {
            if let section = section(at: transport.position) { goInto(section) }
        } else if let (version, show) = versionFromShow {
            go(to: show, at: transport.position + (project.shift(from: version, to: show)?.seconds ?? 0))
        }
    }

    /// To where the playhead is, if that's in it, or its start.
    func goInto(_ section: SongSection) {
        guard let show = song, let song = song(playedIn: section) else { return }
        let now = transport.position
        let place = section.range.contains(now) ? now : section.time.seconds
        let version = section.item[.version].flatMap { project[$0] }.flatMap { $0.isRemoved ? nil : $0.id }
        let shift = version.flatMap { project.shift(from: $0, to: show)?.seconds } ?? section.time.seconds
        go(to: song, version: version, at: place - shift)
    }

    private func go(to song: Item, version: String? = nil, at seconds: Double) {
        let wasPlaying = transport.isPlaying
        choose(song: song)
        guard self.song?.id == song.id else { return }
        if let version, version != song[.version] {
            versionBefore = song[.version]
            versionHeard = version
            reloadSong()
        }
        transport.begin(at: max(0, seconds), plays: wasPlaying)
    }

    // MARK: Finding the songs

    enum ShowSource: String, CaseIterable, Identifiable {
        case timecode, sections
        var id: String { rawValue }
        var name: String { rawValue.capitalized }
    }

    /// All the timecode in the show, by where it is in it.
    private var showRuns: [TimecodeRun] {
        timecode.compactMap(timecodeRuns(of:)).max { $0.count < $1.count } ?? []
    }

    func findSongs(by source: ShowSource) async -> [ShowSong] {
        for stem in timecode { await readTimecode(of: stem) }
        let runs = showRuns
        switch source {
        case .timecode:
            let known = plainSongs.map { song in
                ShowSong.Known(
                    id: song.id, name: song[.name] ?? "Untitled",
                    start: song[.startTimecode].map { Timecode(saved: $0, rate: frameRate) }, length: length(of: song))
            }
            return ShowSong.find(in: runs, of: known, length: length)
        case .sections:
            let half = Ticks(frameRate.ticksPerFrame / 2)
            return sections.map { section in
                let seconds = section.time.seconds
                let run = runs.first { $0.start <= seconds + 0.02 && $0.end > seconds }
                let own =
                    song?[.startTimecode] == nil
                    ? nil : Timecode(at: startTimecode.time + section.time + half, rate: frameRate)
                let there =
                    song(playedIn: section)
                    ?? self.song(named: section.name)
                return ShowSong(
                    name: section.name.isEmpty ? "Track \(section.number)" : section.name, existing: there?.id,
                    start: section.time, end: section.end,
                    timecode: run.map { run in
                        Timecode(
                            frame: run.first.frame + Int64(((seconds - run.start) * run.fps).rounded()),
                            rate: run.first.rate)
                    } ?? own, section: section.id)
            }
        }
    }

    func splitShow(into songs: [ShowSong], named name: String, runsOn: Double, takesMarkers: Bool) {
        guard let song else { return }
        let changes = project.split(
            song, into: songs, named: name, runsOn: Ticks(seconds: runsOn), takesMarkers: takesMarkers,
            list: currentList?.id)
        edit("Split \(song[.name] ?? "show") into tracks", changes)
    }

    // MARK: Lining up

    /// Moves a stem along its song, with any others from the same file.
    /// `seconds` is where the start of its file is, which can be before the
    /// song's.
    func place(_ stem: Stem, at seconds: Double, _ label: String? = nil) {
        guard let song, let media = stem.media else { return }
        let clips = project.all(.clip, of: .version, version(of: song)).filter { $0[.media] == media.id }
        edit(label ?? "Move \(stem.name)", clips.map { Self.move($0, to: Ticks(seconds: seconds)) })
    }

    private static func move(_ clip: Item, to place: Ticks) -> Change {
        var part = MediaPart(URL(filePath: "/"), clip: clip)
        let isWhole = part.length == nil
        part.start = part.time - place
        // it can't start before its file does
        if part.start < Ticks(0) || (isWhole && part.time > Ticks(0)) {
            let time = max(Ticks(0), place)
            part.length = part.length.map { max(Ticks(0), $0 - (time - part.time)) }
            (part.time, part.start) = (time, time - place)
        }
        return Change(clip.id).setting(.time, part.time).setting(.length, part.length)
            .setting(.mediaStart, part.start == Ticks(0) ? nil : part.start)
    }

    /// Whether there are recordings here that could have been started at
    /// different times.
    var canLineUp: Bool {
        canEdit && !isImporting && !isLiningUp
            && Set(stems.filter { $0.url != nil }.compactMap { $0.media?.id }).count > 1
    }

    /// Puts the song's files where they go with each other: by their timecode,
    /// or by how they sound if one has none. What has the timecode stays where
    /// it is, or the longest does.
    func lineUp(isAutomatic: Bool = false) {
        guard let song, canLineUp else { return }
        isLiningUp = true
        Task {
            defer { isLiningUp = false }
            for stem in timecode { await readTimecode(of: stem) }
            for stem in stems where !stem.isTimecode { await readPeaks(of: stem) }
            guard self.song?.id == song.id else { return }
            let files = Dictionary(grouping: stems.filter { $0.url != nil }) { $0.media?.id ?? "" }
            struct File: Sendable {
                var id: String
                var runs: [TimecodeRun]
                var sound: [Peaks]
                var length: Double
                var hasPicture: Bool
            }
            var waiting = files.map { id, stems in
                File(
                    id: id, runs: stems.filter(\.isTimecode).compactMap { timecodeRuns[$0.source] }.flatMap { $0 },
                    sound: stems.filter { !$0.isTimecode }.compactMap { peaks[$0.source] },
                    length: stems[0].media?[.length]?.seconds ?? 0, hasPicture: stems[0].media?.isVideo == true)
            }.sorted {
                ($0.runs.isEmpty ? 1 : 0, -$0.length, $0.id) < ($1.runs.isEmpty ? 1 : 0, -$1.length, $1.id)
            }
            let first = waiting.removeFirst()
            let work = Task.detached(priority: .userInitiated) { [waiting] () -> [String: Double] in
                var placed: [(file: File, at: Double)] = [(first, 0)]
                var waiting = waiting
                // by what's surest: timecode, then a recorder's own files, then sound
                let ways: [@Sendable (File, File) -> Double?] = [
                    { LineUp.shift(of: $0.runs, against: $1.runs) },
                    { !$0.hasPicture && !$1.hasPicture && abs($0.length - $1.length) < 0.05 ? 0 : nil },
                    { $0.sound.isEmpty || $1.sound.isEmpty ? nil : LineUp.shift(of: $0.sound, against: $1.sound) },
                ]
                while !waiting.isEmpty {
                    var next: (place: Int, at: Double)?
                    for way in ways where next == nil {
                        for (place, file) in waiting.enumerated() where next == nil {
                            for other in placed where next == nil {
                                if let shift = way(file, other.file) { next = (place, other.at + shift) }
                            }
                        }
                    }
                    guard let next else { break }
                    placed.append((waiting.remove(at: next.place), next.at))
                }
                return Dictionary(placed.map { ($0.file.id, $0.at) }) { $1 }
            }
            let found = await work.value
            while isImporting { try? await Task.sleep(for: .milliseconds(100)) }
            guard self.song?.id == song.id else { return }
            place(found, from: first.id, in: song, isAutomatic: isAutomatic)
        }
    }

    private func place(_ found: [String: Double], from first: String, in song: Item, isAutomatic: Bool) {
        let clips = project.all(.clip, of: .version, version(of: song))
        guard let still = clips.first(where: { $0[.media] == first }) else { return }
        let origin = -MediaPart(URL(filePath: "/"), clip: still).offset.seconds
        // Nothing to upset yet, so there's room for one that started earlier.
        let isBare = [Kind.marker, .section, .note, .tempo, .lyric].allSatisfy {
            project.all($0, of: .song, song.id).isEmpty
        }
        let early = isBare ? min(0, (found.values.min() ?? 0) + origin) : 0
        let changes = clips.compactMap { clip -> Change? in
            guard let at = clip[.media].flatMap({ found[$0] }) else { return nil }
            return Self.move(clip, to: Ticks(seconds: at + origin - early))
        }
        edit("Line up \(song[.name] ?? "recordings")", changes)
        let left = Set(clips.compactMap { $0[.media] }).subtracting(found.keys).compactMap { project[$0]?[.name] }
        if !left.isEmpty {
            error =
                "\(left.sorted().formatted(.list(type: .and))) couldn't be lined up with the rest. Move \(left.count == 1 ? "it" : "them") by hand, with Starts At in Stem Details."
        }
    }
}

/// Says which songs are where in a show, before they're given their parts.
struct ShowSheet: View {
    let document: Document
    @Environment(\.dismiss) private var dismiss
    @State private var source: Document.ShowSource?
    @State private var songs: [ShowSong] = []
    @State private var isFinding = true
    @State private var name = ""
    @State private var runsOn = 30.0
    @State private var takesMarkers = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Split Show Record into Tracks").font(.title2.bold())
                Spacer()
                Picker("Find them by", selection: $source) {
                    ForEach(Document.ShowSource.allCases) { Text($0.name).tag(Optional($0)) }
                }
                .pickerStyle(.segmented).fixedSize()
            }
            .padding()
            Divider()
            if isFinding {
                ProgressView("Looking for the tracks…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if songs.isEmpty {
                ContentUnavailableView(
                    "No Tracks Found", systemImage: "music.note.list",
                    description: Text(
                        source == .sections
                            ? "Add a section where each track starts, then come back."
                            : "The show's timecode doesn't match any track's start timecode. Add a section where each track starts, and find them by those."
                    ))
            } else {
                List { ForEach($songs) { ShowSongRow(document: document, song: $0) } }.listStyle(.inset)
            }
            Divider()
            footer.padding()
        }
        .frame(width: 720, height: 540)
        .task(id: source) { await find() }
        .onAppear { name = document.song?[.name] ?? "Show" }
    }

    private func find() async {
        isFinding = true
        if let source {
            songs = await document.findSongs(by: source)
            isFinding = false
        } else {
            // whichever finds any, before it's been chosen
            let isByTimecode = await !document.findSongs(by: .timecode).isEmpty
            source = isByTimecode ? .timecode : .sections
        }
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                LabeledContent("Version") { TextField("Version", text: $name).labelsHidden().frame(width: 220) }
                    .help("What each track calls its part of this show record")
                Spacer()
                Stepper(
                    runsOn == 0 ? "Stops at the next track" : "Carries on \(Int(runsOn)) s into the next track",
                    value: $runsOn, in: 0...120, step: 10)
            }
            HStack {
                Toggle("Copy the show record's markers and notes", isOn: $takesMarkers)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Split") {
                    document.splitShow(into: songs, named: name, runsOn: runsOn, takesMarkers: takesMarkers)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isFinding || name.isEmpty || !songs.contains(where: \.isOn))
            }
        }
    }
}

private struct ShowSongRow: View {
    let document: Document
    @Binding var song: ShowSong

    var body: some View {
        HStack {
            Toggle("Include", isOn: $song.isOn).labelsHidden()
            Text(clock(song.start.seconds)).monospacedDigit().frame(width: 56, alignment: .trailing)
            Text("to \(clock(song.end.seconds))").monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Group {
                if song.existing == nil {
                    TextField("Track name", text: $song.name)
                } else {
                    Text("New version of").foregroundStyle(.secondary)
                    Spacer()
                }
                Picker("Track", selection: $song.existing) {
                    Text("New Track").tag(String?.none)
                    Divider()
                    ForEach(document.plainSongs) { Text($0[.name] ?? "Untitled").tag(String?.some($0.id)) }
                }
                .labelsHidden().fixedSize()
            }
            .disabled(!song.isOn)
            Text(song.timecode?.description ?? "").monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 88, alignment: .trailing)
        }
        .opacity(song.isOn ? 1 : 0.6)
    }
}
