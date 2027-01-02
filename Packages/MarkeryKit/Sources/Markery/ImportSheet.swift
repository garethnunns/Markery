import MarkeryModel
import SwiftUI

/// What an import would add, to check and change first.
struct ImportSheet: View {
    @Bindable var document: Document

    private var tracks: [ImportPlan.Track] { document.plan?.tracks ?? [] }
    private var hasAnything: Bool { count > 0 || tracks.contains { !$0.parts.isEmpty } }
    /// Nothing's typed that isn't timecode.
    private var canUseStarts: Bool {
        guard let plan = document.plan else { return true }
        return plan.tracks.allSatisfy { $0.isToldStart || $0.start.isEmpty || plan.timecode($0.start) != nil }
    }
    private var count: Int { tracks.reduce(0) { $0 + $1.stems.count } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Import").font(.title2.bold())
                Spacer()
                let wholes = tracks.filter { $0.whole != nil }
                if wholes.count > 1, document.splitter != nil {
                    Toggle(
                        "Split All into Stems",
                        isOn: Binding<Bool>(
                            get: { wholes.allSatisfy(\.splits) },
                            set: { isOn in
                                for place in tracks.indices { document.plan?.tracks[place].splits = isOn }
                            }))
                }
                if tracks.count > 1, count > 0, document.transcriber != nil {
                    Toggle(
                        "Transcribe All",
                        isOn: Binding<Bool>(
                            get: { tracks.allSatisfy(\.transcribes) },
                            set: { isOn in
                                for place in tracks.indices { document.plan?.tracks[place].transcribes = isOn }
                            }))
                }
                if count > 0, let plan = Binding($document.plan) {
                    Toggle("Normalise", isOn: plan.normalises)
                        .help("Trims each track so its loudest moment is at 0 dB")
                }
                if tracks.count > 1 {
                    Button("Make One Track") { document.plan?.join() }.help("Use all of these as one track's stems")
                }
            }
            .padding()
            Divider()
            if let plan = Binding($document.plan) {
                List {
                    ForEach(plan.tracks) { track in
                        Section { TrackPlan(document: document, track: track) }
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

private enum Keeping: Hashable {
    case copy, link
    case smaller(VideoSize)
}

extension ImportPlan.Stem {
    fileprivate var keeping: Keeping {
        get { smaller.map { .smaller($0) } ?? (copies ? .copy : .link) }
        set {
            copies = newValue == .copy
            if case .smaller(let size) = newValue { smaller = size } else { smaller = nil }
        }
    }
}

private struct TrackPlan: View {
    let document: Document
    @Binding var track: ImportPlan.Track

    var body: some View {
        HStack {
            Image(systemName: "music.note").foregroundStyle(.secondary)
            if track.existing == nil {
                TextField("Track name", text: $track.name).font(.headline)
            } else {
                Text("Add to").font(.headline)
                Spacer()
            }
            Picker("Track", selection: $track.existing) {
                Text("New Track").tag(String?.none)
                Divider()
                ForEach(document.project.all(.track).sorted(by: .name)) {
                    Text($0[.name] ?? "Untitled").tag(String?.some($0.id))
                }
            }
            .labelsHidden().fixedSize()
            .onChange(of: track.existing) { document.rematch(&track) }
            if track.stems.count > 1, track.version == nil {
                Button("Split") { document.plan?.split(track.id) }.help("Make each of these a track")
            }
            RemoveButton { document.plan?.tracks.removeAll { $0.id == track.id } }
        }
        .disabled(document.isImporting)
        if let sheet = track.sheet { SheetParts(document: document, sheet: sheet, track: $track) }
        if track.existing != nil, track.sheet == nil, !track.stems.isEmpty { version }
        if track.existing == nil, track.stems.contains(where: { $0.file.length >= Ticks(seconds: 1_200) }) {
            Toggle("Show record", isOn: $track.isShow).padding(.leading, 22).disabled(document.isImporting)
                .help("You can split it into its tracks afterwards")
        }
        if !track.isToldStart { start }
        ForEach($track.stems) { $stem in
            HStack {
                if track.version != nil { replaces($stem) }
                if track.version == nil || stem.replaces == nil {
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
                Picker("Copy or link", selection: $stem.keeping) {
                    Text("Copy").tag(Keeping.copy)
                    Text("Link").tag(Keeping.link)
                    if stem.file.isVideo {
                        Divider()
                        ForEach(VideoSize.allCases, id: \.self) {
                            Text("Copy at \($0.name)").tag(Keeping.smaller($0))
                        }
                    }
                }
                .labelsHidden().fixedSize()
                RemoveButton { track.stems.removeAll { $0.id == stem.id } }
            }
            .help(stem.file.url.lastPathComponent)
            .padding(.leading, 22)
            .disabled(document.isImporting)
        }
        if track.whole != nil, !track.isShow, track.version == nil, document.splitter != nil {
            Toggle("Split into stems", isOn: $track.splits).padding(.leading, 22).disabled(document.isImporting)
                .help("They're added muted, once it's done")
        }
        if !track.stems.isEmpty, !track.isShow, track.version == nil, document.transcriber != nil {
            Toggle("Transcribe the lyrics", isOn: $track.transcribes).padding(.leading, 22)
                .disabled(document.isImporting)
        }
    }

    private var start: some View {
        HStack {
            Text("Starts at")
            TextField("Starts at", text: $track.start, prompt: Text("00:00:00:00"))
                .labelsHidden().monospacedDigit().frame(width: 110)
                .foregroundStyle(
                    track.start.isEmpty || document.plan?.timecode(track.start) != nil
                        ? Color.primary : Color(hex: Colours.warning))
            if let found = track.found, let plan = document.plan {
                let text = plan.start(of: track)
                if text != track.start {
                    Button("Use \(text) from \(name(found.source))") { track.start = text }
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
                    get: { track.version != nil },
                    set: { isOn in
                        track.version =
                            isOn
                            ? .init(name: document.project.nextVersion(of: track.existing ?? "")) : nil
                        if isOn { (track.splits, track.transcribes) = (false, false) }
                    }))
            if track.version != nil {
                TextField(
                    "Version",
                    text: Binding(get: { track.version?.name ?? "" }, set: { track.version?.name = $0 })
                )
                .frame(width: 140)
                Toggle(
                    "Keep the stems it doesn't have",
                    isOn: Binding(
                        get: { track.version?.keepsOthers ?? true }, set: { track.version?.keepsOthers = $0 }))
            }
        }
        .padding(.leading, 22).disabled(document.isImporting)
    }

    private func replaces(_ stem: Binding<ImportPlan.Stem>) -> some View {
        Picker("Which stem it is", selection: stem.replaces) {
            Text("New Stem").tag(String?.none)
            Divider()
            ForEach(document.project.all(.stem, of: .track, track.existing ?? "").sorted(by: .order)) {
                Text($0[.name] ?? "Untitled").tag(String?.some($0.id))
            }
        }
        .labelsHidden().frame(width: 160)
    }
}

/// What there is besides audio, to take or leave.
private struct SheetParts: View {
    let document: Document
    let sheet: TrackSheet
    @Binding var track: ImportPlan.Track

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                ForEach(TrackSheet.Part.allCases.filter(sheet.parts.contains), id: \.self) { part in
                    Toggle(
                        name(part),
                        isOn: Binding(
                            get: { track.parts.contains(part) },
                            set: { isOn in if isOn { track.parts.insert(part) } else { track.parts.remove(part) } }))
                }
            }
            if let id = track.existing, let there = document.project[id] {
                if hasOwn(id), !track.parts.isDisjoint(with: [.markers, .sections, .lyrics]) {
                    Toggle("Replace those that \(there[.name] ?? "the track") has", isOn: $track.replaces)
                }
                if track.parts.contains(.tempo), !document.project.all(.tempo, of: .track, id).isEmpty {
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
        (track.parts.contains(.markers) && !document.project.all(.marker, of: .track, id).isEmpty)
            || (track.parts.contains(.sections) && !document.project.all(.section, of: .track, id).isEmpty)
            || (track.parts.contains(.lyrics) && !document.project.all(.lyric, of: .track, id).isEmpty)
    }

    private func name(_ part: TrackSheet.Part) -> String {
        switch part {
        case .markers:
            [
                (sheet.markerCount, "marker"), (sheet.lanes.count { !$0.curve.isEmpty }, "curve"),
            ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: ", ")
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
