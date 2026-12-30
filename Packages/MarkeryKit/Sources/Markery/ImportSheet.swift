import MarkeryModel
import SwiftUI

/// What an import would add, to check and change first.
struct ImportSheet: View {
    @Bindable var document: Document

    private var songs: [ImportPlan.Song] { document.plan?.songs ?? [] }
    private var hasAnything: Bool { count > 0 || songs.contains { !$0.parts.isEmpty } }
    /// Nothing's typed that isn't timecode.
    private var canUseStarts: Bool {
        guard let plan = document.plan else { return true }
        return plan.songs.allSatisfy { $0.isToldStart || $0.start.isEmpty || plan.timecode($0.start) != nil }
    }
    private var count: Int { songs.reduce(0) { $0 + $1.stems.count } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Import").font(.title2.bold())
                Spacer()
                let wholes = songs.filter { $0.whole != nil }
                if wholes.count > 1, document.splitter != nil {
                    Toggle(
                        "Split All into Stems",
                        isOn: Binding<Bool>(
                            get: { wholes.allSatisfy(\.splits) },
                            set: { isOn in
                                for place in songs.indices { document.plan?.songs[place].splits = isOn }
                            }))
                }
                if songs.count > 1, document.transcriber != nil {
                    Toggle(
                        "Transcribe All",
                        isOn: Binding<Bool>(
                            get: { songs.allSatisfy(\.transcribes) },
                            set: { isOn in
                                for place in songs.indices { document.plan?.songs[place].transcribes = isOn }
                            }))
                }
                if count > 0, let plan = Binding($document.plan) {
                    Toggle("Normalise", isOn: plan.normalises)
                        .help("Trims each track so its loudest moment is at 0 dB")
                }
                if songs.count > 1 {
                    Button("Make One Track") { document.plan?.join() }.help("Use all of these as one track's stems")
                }
            }
            .padding()
            Divider()
            if let plan = Binding($document.plan) {
                List {
                    ForEach(plan.songs) { song in
                        Section { SongPlan(document: document, song: song) }
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            footer.padding()
        }
        .frame(width: 680, height: 520)
        .interactiveDismissDisabled(document.isImporting)
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !document.unreadable.isEmpty {
                Label(
                    "Couldn't read \(document.unreadable.map(\.lastPathComponent).formatted(.list(type: .and)))",
                    systemImage: "exclamationmark.triangle"
                )
                .foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                if let done = document.imported {
                    ProgressView(value: Double(min(done, count)), total: Double(max(1, count))).frame(width: 220)
                    Text("\(done) of \(count)").monospacedDigit().foregroundStyle(.secondary)
                } else {
                    if count > 0 {
                        Text("Either copy files into the project folder or link to their location on disk")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { document.cancelImport() }.keyboardShortcut(.cancelAction)
                Button("Import") { document.performImport() }.keyboardShortcut(.defaultAction)
                    .disabled(document.isImporting || !hasAnything || !canUseStarts)
            }
        }
    }
}

private struct SongPlan: View {
    let document: Document
    @Binding var song: ImportPlan.Song

    var body: some View {
        HStack {
            Image(systemName: "music.note").foregroundStyle(.secondary)
            if song.existing == nil {
                TextField("Track name", text: $song.name).font(.headline)
            } else {
                Text("Add to").font(.headline)
                Spacer()
            }
            Picker("Track", selection: $song.existing) {
                Text("New Track").tag(String?.none)
                Divider()
                ForEach(document.project.all(.song).sorted(by: .name)) {
                    Text($0[.name] ?? "Untitled").tag(String?.some($0.id))
                }
            }
            .labelsHidden().fixedSize()
            .onChange(of: song.existing) { document.rematch(&song) }
            if song.stems.count > 1, song.version == nil {
                Button("Split") { document.plan?.split(song.id) }.help("Make each of these a track")
            }
            RemoveButton { document.plan?.songs.removeAll { $0.id == song.id } }
        }
        .disabled(document.isImporting)
        if let sheet = song.sheet { SheetParts(document: document, sheet: sheet, song: $song) }
        if song.existing != nil, song.sheet == nil, !song.stems.isEmpty { version }
        if song.existing == nil, song.stems.contains(where: { $0.file.length >= Ticks(seconds: 1_200) }) {
            Toggle("Show record", isOn: $song.isShow).padding(.leading, 22).disabled(document.isImporting)
                .help("You can split it into its tracks afterwards")
        }
        if !song.isToldStart { start }
        ForEach($song.stems) { $stem in
            HStack {
                if song.version != nil { replaces($stem) }
                if song.version == nil || stem.replaces == nil {
                    Picker("Stem", selection: $stem.stemType) {
                        Text("None").tag(String?.none)
                        Divider()
                        ForEach(document.stemTypes, id: \.id) { type in
                            Label(type.name, stem: type.icon).tag(String?.some(type.id))
                        }
                    }
                    .labelsHidden().frame(width: 160)
                    TextField("Stem name", text: $stem.name)
                } else {
                    Text(stem.file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                Text(clock(stem.file.length.seconds)).monospacedDigit().foregroundStyle(.secondary)
                Picker("Copy or link", selection: $stem.copies) {
                    Text("Copy").tag(true)
                    Text("Link").tag(false)
                }
                .labelsHidden().fixedSize()
                RemoveButton { song.stems.removeAll { $0.id == stem.id } }
            }
            .help(stem.file.url.lastPathComponent)
            .padding(.leading, 22)
            .disabled(document.isImporting)
        }
        if song.whole != nil, !song.isShow, song.version == nil, document.splitter != nil {
            Toggle("Split into stems", isOn: $song.splits).padding(.leading, 22).disabled(document.isImporting)
                .help("They're added muted, once it's done")
        }
        if !song.stems.isEmpty, !song.isShow, song.version == nil, document.transcriber != nil {
            Toggle("Transcribe the lyrics", isOn: $song.transcribes).padding(.leading, 22)
                .disabled(document.isImporting)
        }
    }

    private var start: some View {
        HStack {
            Text("Starts at")
            TextField("Starts at", text: $song.start, prompt: Text("00:00:00:00"))
                .labelsHidden().monospacedDigit().frame(width: 110)
                .foregroundStyle(
                    song.start.isEmpty || document.plan?.timecode(song.start) != nil
                        ? Color.primary : Color(hex: Colours.warning))
            if let found = song.found, let plan = document.plan {
                let text = plan.start(of: song)
                if text != song.start {
                    Button("Use \(text) from \(name(found.source))") { song.start = text }
                } else {
                    Text("From \(name(found.source))").foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.leading, 22).disabled(document.isImporting)
    }

    private func name(_ source: MediaFile.Start.Source) -> String {
        switch source {
        case .ltc: "its LTC"
        case .video: "the video"
        case .file: "the file"
        }
    }

    @ViewBuilder private var version: some View {
        HStack {
            Toggle(
                "As a new version",
                isOn: Binding(
                    get: { song.version != nil },
                    set: { isOn in
                        song.version =
                            isOn
                            ? .init(name: document.project.nextVersion(of: song.existing ?? "")) : nil
                        if isOn { (song.splits, song.transcribes) = (false, false) }
                    }))
            if song.version != nil {
                TextField(
                    "Version",
                    text: Binding(get: { song.version?.name ?? "" }, set: { song.version?.name = $0 })
                )
                .frame(width: 140)
                Toggle(
                    "Keep the stems it doesn't have",
                    isOn: Binding(
                        get: { song.version?.keepsOthers ?? true }, set: { song.version?.keepsOthers = $0 }))
            }
        }
        .padding(.leading, 22).disabled(document.isImporting)
    }

    private func replaces(_ stem: Binding<ImportPlan.Stem>) -> some View {
        Picker("Which stem it is", selection: stem.replaces) {
            Text("New Stem").tag(String?.none)
            Divider()
            ForEach(document.project.all(.track, of: .song, song.existing ?? "").sorted(by: .order)) {
                Text($0[.name] ?? "Untitled").tag(String?.some($0.id))
            }
        }
        .labelsHidden().frame(width: 160)
    }
}

/// What there is besides audio, to take or leave.
private struct SheetParts: View {
    let document: Document
    let sheet: SongSheet
    @Binding var song: ImportPlan.Song

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                ForEach(SongSheet.Part.allCases.filter(sheet.parts.contains), id: \.self) { part in
                    Toggle(
                        name(part),
                        isOn: Binding(
                            get: { song.parts.contains(part) },
                            set: { isOn in if isOn { song.parts.insert(part) } else { song.parts.remove(part) } }))
                }
            }
            if let id = song.existing, let there = document.project[id] {
                if hasOwn(id), !song.parts.isDisjoint(with: [.markers, .sections, .lyrics]) {
                    Toggle("Replace those that \(there[.name] ?? "the track") has", isOn: $song.replaces)
                }
                if song.parts.contains(.tempo), !document.project.all(.tempo, of: .song, id).isEmpty {
                    Text("Its beat grid will be replaced.").foregroundStyle(.secondary)
                }
            }
            ForEach(sheet.notices, id: \.self) { notice in
                Label(notice, systemImage: "info.circle").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 22).padding(.vertical, 4).disabled(document.isImporting)
    }

    private func hasOwn(_ id: String) -> Bool {
        (song.parts.contains(.markers) && !document.project.all(.marker, of: .song, id).isEmpty)
            || (song.parts.contains(.sections) && !document.project.all(.section, of: .song, id).isEmpty)
            || (song.parts.contains(.lyrics) && !document.project.all(.lyric, of: .song, id).isEmpty)
    }

    private func name(_ part: SongSheet.Part) -> String {
        switch part {
        case .markers: sheet.markerCount == 1 ? "1 marker" : "\(sheet.markerCount) markers"
        case .sections: sheet.sections.count == 1 ? "1 section" : "\(sheet.sections.count) sections"
        case .tempo: "Beat grid"
        case .lyrics: sheet.lyrics.count == 1 ? "1 line of lyrics" : "\(sheet.lyrics.count) lines of lyrics"
        case .start:
            "Starts at "
                + Timecode(
                    at: sheet.start! + Ticks(document.frameRate.ticksPerFrame / 2),
                    rate: document.project.all(.project).first?[.frameRate] ?? sheet.rate ?? .fps25
                ).description
        }
    }
}

private struct RemoveButton: View {
    let action: () -> Void

    var body: some View {
        Button("Leave Out", systemImage: "xmark.circle.fill", action: action)
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Leave this out")
    }
}
