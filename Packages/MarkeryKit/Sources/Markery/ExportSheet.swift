import AppKit
import MarkeryFormats
import MarkeryModel
import SwiftUI
import UniformTypeIdentifiers

/// Somewhere that tracks can be exported to.
enum Destination: String, CaseIterable, Identifiable {
    case reaper, cuePilot, premiere, afterEffects, stems, table

    /// What can be left out, or chosen.
    enum Option { case media, sections, lyrics, lanes, times }

    var id: String { rawValue }
    var name: String {
        switch self {
        case .reaper: "Reaper"
        case .cuePilot: "CuePilot"
        case .premiere: "Premiere"
        case .afterEffects: "After Effects"
        case .stems: "Stems"
        case .table: "Table"
        }
    }
    var icon: String {
        switch self {
        case .reaper: "slider.horizontal.3"
        case .cuePilot: "video"
        case .premiere: "film"
        case .afterEffects: "sparkles.rectangle.stack"
        case .stems: "waveform"
        case .table: "tablecells"
        }
    }
    /// What the file's name ends with. Stems are a folder.
    var type: String {
        switch self {
        case .reaper: "rpp"
        case .cuePilot: "cue"
        case .premiere: "xml"
        case .afterEffects: "jsx"
        case .stems: ""
        case .table: "csv"
        }
    }
    var options: Set<Option> {
        switch self {
        case .reaper, .premiere, .afterEffects: [.media, .sections, .lyrics, .lanes]
        case .cuePilot: [.sections, .lyrics, .lanes]
        case .stems: []
        case .table: [.sections, .lyrics, .lanes, .times]
        }
    }
    var how: String {
        switch self {
        case .reaper:
            "A project to open in Reaper, with the stems, tempo, markers and sections."
        case .cuePilot:
            "One file to import in CuePilot, with each list as a rundown, and the bars, sections, lyrics and start timecode. Lanes are notify tracks, or mixes if all their markers start with a camera, such as CAM 3 - Wide. Audio isn't in it."
        case .premiere:
            "A file to import in Premiere, with the track as a sequence. Each lane has a video track, with its markers on a clear clip that fades as they do. Lyrics are in a subtitle file beside it, to import as captions."
        case .afterEffects:
            "A script to run in After Effects, with File > Scripts > Run Script File. It adds a comp, with a null for each lane and a text layer for the lyrics. Run a newer one and it changes what's there."
        case .stems:
            "A folder with a WAV for each stem. They all start where the track does, so they line up in any DAW."
        case .table:
            "A CSV file to open in a spreadsheet or Reaper, with a row for each marker."
        }
    }
}

/// What to export, and as what. It's for this Mac.
struct ExportChoice {
    var destination = Destination.reaper
    var media = true
    var sections = true
    var lyrics = true
    /// The lanes to leave out.
    var without: Set<String> = []
    var times = TimeStyle.clock

    init() {}

    init(_ defaults: UserDefaults) {
        func isOn(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        destination = defaults.string(forKey: "exportTo").flatMap(Destination.init) ?? .reaper
        (media, sections, lyrics) = (isOn("exportMedia"), isOn("exportSections"), isOn("exportLyrics"))
        without = Set(defaults.stringArray(forKey: "exportWithout") ?? [])
        times = defaults.string(forKey: "exportTimes").flatMap(TimeStyle.init) ?? .clock
    }

    func keep(_ defaults: UserDefaults) {
        defaults.set(destination.rawValue, forKey: "exportTo")
        defaults.set(media, forKey: "exportMedia")
        defaults.set(sections, forKey: "exportSections")
        defaults.set(lyrics, forKey: "exportLyrics")
        defaults.set(without.sorted(), forKey: "exportWithout")
        defaults.set(times.rawValue, forKey: "exportTimes")
    }

    /// Without what isn't wanted.
    func taking(_ sheet: TrackSheet) -> TrackSheet {
        var sheet = sheet
        let has = destination.options
        if has.contains(.media), !media { sheet.stems = [] }
        if has.contains(.sections), !sections { sheet.sections = [] }
        if has.contains(.lyrics), !lyrics { sheet.lyrics = [] }
        if has.contains(.lanes) { sheet.lanes.removeAll { without.contains($0.id) } }
        return sheet
    }
}

extension Document {
    /// Writes one track to a file, or a folder of its stems in this one.
    /// Answers what was made.
    @discardableResult func export(_ track: Item, _ choice: ExportChoice, to url: URL) async throws -> URL {
        if choice.destination == .stems { return try await exportStems(of: track, in: url) }
        let whole = sheet(of: track)
        let sheet = choice.taking(whole)
        switch choice.destination {
        case .reaper:
            let paths = try copyAudio(of: sheet, beside: url)
            try Data(sheet.reaper { paths[$0.url] ?? $0.url.path }.utf8).write(to: url, options: .atomic)
        case .cuePilot: try exportCuePilot([track], choice, to: url)
        case .premiere, .afterEffects:
            let video = whole.stems.first(where: \.isVideo)?.url
            try await write(sheet, for: choice.destination, to: url, video: video)
        case .table:
            let isTabbed = url.pathExtension.lowercased() == "tsv"
            // Excel takes it for something older than UTF-8 without the mark.
            try Data("\u{FEFF}\(sheet.csv(choice.times, separator: isTabbed ? "\t" : ","))".utf8)
                .write(to: url, options: .atomic)
        case .stems: break
        }
        return url
    }

    /// Writes them all to one CuePilot file. Each list that's all there is a
    /// rundown, and the rest are in one for the first list they're in.
    func exportCuePilot(_ tracks: [Item], _ choice: ExportChoice, to url: URL) throws {
        let wanted = Set(tracks.map(\.id))
        let groups =
            lists.map { (id: $0.id, name: $0[.name] ?? "List", tracks: rows(in: $0).map(\.track)) }
            + [(id: "", name: name, tracks: loose.map(\.track))]
        let whole = groups.filter { !$0.tracks.isEmpty && wanted.isSuperset(of: $0.tracks.map(\.id)) }.map(\.id)
        var left = wanted.subtracting(groups.filter { whole.contains($0.id) }.flatMap(\.tracks).map(\.id))
        let rundowns = groups.compactMap { group -> CuePilot.Rundown? in
            var tracks = group.tracks
            if !whole.contains(group.id) { tracks = tracks.filter { left.remove($0.id) != nil } }
            guard !tracks.isEmpty else { return nil }
            return .init(id: group.id, name: group.name, tracks: tracks.map { choice.taking(sheet(of: $0)) })
        }
        guard rundowns.flatMap(\.tracks).contains(where: { !$0.parts.subtracting([.start]).isEmpty }) else {
            throw FormatError.unreadable("There's nothing to export in those tracks.")
        }
        try CuePilot.write(rundowns, called: name).write(to: url, options: .atomic)
    }

    /// Writes several, in a new folder in this one. Tracks with nothing to
    /// write are left out, and named.
    func export(
        _ tracks: [Item], _ choice: ExportChoice, in place: URL, progress: (Int) -> Void = { _ in }
    ) async throws -> (folder: URL, empty: [String]) {
        let folder = Self.free("\(name) \(choice.destination.name)", in: place)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var empty: [String] = []
        do {
            for (done, track) in tracks.enumerated() {
                progress(done)
                try Task.checkCancellation()
                let name = track[.name] ?? "Untitled"
                let sheet = choice.taking(sheet(of: track))
                let hasSound = stems(of: track).contains { !$0.isVideo && $0.part != nil }
                let isEmpty =
                    switch choice.destination {
                    case .stems: !hasSound
                    case .table: sheet.parts.isDisjoint(with: [.markers, .sections, .lyrics])
                    default: sheet.parts.subtracting([.start]).isEmpty && sheet.stems.isEmpty
                    }
                guard !isEmpty else {
                    empty.append(name)
                    continue
                }
                let type = choice.destination.type
                try await export(
                    track, choice, to: type.isEmpty ? folder : Self.free(Self.fileName(name), type, in: folder))
            }
            guard empty.count < tracks.count else {
                throw FormatError.unreadable("There's nothing to export in those tracks.")
            }
        } catch {
            // it was made here, and half of them would look like all of them
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return (folder, empty)
    }

    /// A name that nothing there has: Kick, then Kick 2.
    static func free(_ name: String, _ type: String = "", in folder: URL) -> URL {
        let end = type.isEmpty ? "" : ".\(type)"
        let plain = fileName(name)
        return ([plain] + (2...9_999).map { "\(plain) \($0)" }).lazy.map { folder.appending(path: $0 + end) }
            .first { !FileManager.default.fileExists(atPath: $0.path) }!
    }
}

/// Where tracks go, which of them, and what of them.
struct ExportSheet: View {
    let document: Document
    /// Asks where: a file's name for one, or nil for a folder.
    let place: (_ destination: Destination, _ name: String?) async -> URL?
    @State var choice = ExportChoice(.standard)
    @State var tracks: Set<String> = []
    @State private var exporting: Task<Void, Never>?
    @State private var done = 0
    @State private var problem: String?

    private var lanes: [Lane] {
        let used = Set(
            [Kind.marker, .point, .pattern].flatMap { document.project.all($0) }
                .filter { $0[.track].map(tracks.contains) == true }.compactMap { $0[.lane] })
        return document.lanes.filter { used.contains($0.id) }
    }
    /// In the order they're in, each once.
    private var chosen: [Item] {
        var seen: Set<String> = []
        return groups.flatMap(\.tracks).filter { tracks.contains($0.id) && seen.insert($0.id).inserted }
    }
    private var groups: [(name: String, tracks: [Item])] {
        (document.lists.map { ($0[.name] ?? "List", document.rows(in: $0).map(\.track)) }
            + [("Not in a list", document.loose.map(\.track))]).filter { !$0.1.isEmpty }
    }

    var body: some View {
        HStack(spacing: 0) {
            List(Destination.allCases, selection: Binding($choice.destination)) {
                Label($0.name, systemImage: $0.icon).tag($0)
            }
            .listStyle(.sidebar).frame(width: 160)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                Text("Export to \(choice.destination.name)").font(.title2.bold())
                Text(choice.destination.how).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
                HStack(alignment: .top, spacing: 14) {
                    trackList
                    if !choice.destination.options.isEmpty { parts.frame(width: 220) }
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                }
                HStack {
                    if exporting != nil, tracks.count > 1 {
                        ProgressView(value: Double(done), total: Double(tracks.count)).frame(width: 160)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) {
                        if let exporting { exporting.cancel() } else { document.exchange = nil }
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Export…", action: export).keyboardShortcut(.defaultAction)
                        .disabled(tracks.isEmpty || exporting != nil)
                }
            }
            .padding(20)
        }
        .frame(width: 760, height: 540).interactiveDismissDisabled(exporting != nil)
        .onAppear { if tracks.isEmpty, let track = document.track { tracks = [track.id] } }
    }

    private var trackList: some View {
        List {
            ForEach(groups, id: \.name) { group in
                Section {
                    ForEach(group.tracks) { track in
                        Toggle(track[.name] ?? "Untitled", isOn: isIn($tracks, track.id)).lineLimit(1)
                    }
                } header: {
                    HStack {
                        Text(group.name)
                        Spacer()
                        let all = Set(group.tracks.map(\.id))
                        let isAll = tracks.isSuperset(of: all)
                        Button(isAll ? "None" : "All") {
                            if isAll { tracks.subtract(all) } else { tracks.formUnion(all) }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .listStyle(.bordered).disabled(exporting != nil)
    }

    private var parts: some View {
        List {
            let options = choice.destination.options
            Section("Include") {
                if options.contains(.media) { Toggle("Audio and video", isOn: $choice.media) }
                if options.contains(.sections) { Toggle("Sections", isOn: $choice.sections) }
                if options.contains(.lyrics) { Toggle("Lyrics", isOn: $choice.lyrics) }
            }
            if !lanes.isEmpty {
                Section("Lanes") {
                    ForEach(lanes) { lane in
                        Toggle(
                            isOn: Binding(
                                get: { !choice.without.contains(lane.id) },
                                set: {
                                    if $0 { choice.without.remove(lane.id) } else { choice.without.insert(lane.id) }
                                }
                            )
                        ) {
                            Label {
                                Text(lane.name).lineLimit(1)
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(Color(hex: lane.colour))
                            }
                        }
                    }
                }
            }
            if options.contains(.times) {
                Section("Times") {
                    Picker("Times", selection: $choice.times) {
                        Text("Minutes and seconds").tag(TimeStyle.clock)
                        Text("Timecode").tag(TimeStyle.timecode)
                        Text("Seconds").tag(TimeStyle.seconds)
                    }
                    .labelsHidden().pickerStyle(.radioGroup)
                }
            }
        }
        .listStyle(.bordered).disabled(exporting != nil)
    }

    private func isIn(_ set: Binding<Set<String>>, _ one: String) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(one) },
            set: { if $0 { set.wrappedValue.insert(one) } else { set.wrappedValue.remove(one) } })
    }

    private func export() {
        let (all, choice) = (chosen, choice)
        guard let first = all.first else { return }
        choice.keep(.standard)
        problem = nil
        exporting = Task {
            defer { (exporting, done) = (nil, 0) }
            let isOne = all.count == 1
            let isCuePilot = choice.destination == .cuePilot
            let isFile = isCuePilot || isOne && choice.destination != .stems
            let name = isOne ? first[.name] ?? "Track" : document.name
            guard let url = await place(choice.destination, isFile ? name : nil) else { return }
            do {
                var empty: [String] = []
                if isCuePilot {
                    try document.exportCuePilot(all, choice, to: url)
                } else if isFile {
                    try await document.export(first, choice, to: url)
                } else {
                    let folder: URL
                    if isOne {
                        folder = try await document.export(first, choice, to: url)
                    } else {
                        (folder, empty) = try await document.export(all, choice, in: url) { done = $0 }
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
                document.exchange = nil
                if !empty.isEmpty {
                    document.error =
                        "The rest were exported, but there was nothing to export in \(empty.formatted(.list(type: .and)))."
                }
            } catch is CancellationError {} catch FormatError.unreadable(let why) { problem = why } catch {
                problem = "It couldn't be exported. \(error.localizedDescription)"
            }
        }
    }
}

extension ProjectWindow {
    @objc func export(_ sender: Any?) { project.exchange = .export }

    /// Asks where an export goes, over the sheet that it's asked from.
    func place(for destination: Destination, named name: String?) async -> URL? {
        guard let window = window?.attachedSheet ?? window else { return nil }
        let panel: NSSavePanel
        if let name {
            panel = NSSavePanel()
            panel.nameFieldStringValue = "\(name).\(destination.type)"
            panel.allowedContentTypes =
                ([destination.type] + (destination == .table ? ["tsv"] : [])).map {
                    UTType(filenameExtension: $0) ?? .data
                }
        } else {
            let open = NSOpenPanel()
            (open.canChooseFiles, open.canChooseDirectories, open.canCreateDirectories) = (false, true, true)
            open.message = "Choose where to put the new folder."
            panel = open
        }
        panel.prompt = "Export"
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }
}
