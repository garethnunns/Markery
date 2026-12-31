import MarkeryModel
import SwiftUI
import UniformTypeIdentifiers

extension Document {
    static func isProject(_ url: URL) -> Bool { url.pathExtension.lowercased() == "markery" }

    /// Opens another project to take from. Only to read: it doesn't get so much
    /// as a note of who had it open.
    func offer(project url: URL) {
        guard canEdit, !isImporting, exchange == nil else { return }
        guard url.standardizedFileURL != self.url.standardizedFileURL else {
            error = "That's this project."
            return
        }
        let nowhere = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        guard let other = try? ProjectFile(opening: url, person: "", memory: nowhere) else {
            error = "\(url.lastPathComponent) couldn't be opened."
            return
        }
        guard !other.project.all(.track).isEmpty || !other.project.all(.lane).isEmpty else {
            error = "There's nothing in \(url.lastPathComponent) yet."
            return
        }
        self.other = other
        exchange = .project
    }

    func take(_ wanted: Taking, from other: ProjectFile, then: @escaping @MainActor (Edit?) -> Void) {
        let before = Set(project.all(.track).map(\.id))
        nonisolated(unsafe) let other = other
        let work = { @Sendable (file: ProjectFile, list: String?, progress: @Sendable (Int) throws -> Void) in
            try file.perform(wanted, from: other, into: list, progress: progress)
        }
        importing(work) {
            [self] edit in
            if let edit {
                let rows: [Row] = lists.flatMap { self.rows(in: $0) } + loose
                if let added = rows.first(where: { !before.contains($0.track.id) }) { selection = added.id }
                // with nothing in them yet, they'd be hidden
                for change in edit.set where change.fields["kind"] == .string(Kind.lane.rawValue) { keep(change.id) }
            }
            then(edit)
        }
    }
}

extension Taking.Part {
    var name: String {
        switch self {
        case .stems: "Stems"
        case .markers: "Markers"
        case .sections: "Sections"
        case .tempo: "Beat grid"
        case .lyrics: "Lyrics"
        case .notes: "Notes"
        }
    }
}

/// What to take from another project.
struct ProjectImportSheet: View {
    let document: Document
    let other: ProjectFile
    @State var choice = Choice()
    @State private var isImporting = false

    /// What's been picked, apart from the sheet so it can be tested.
    struct Choice {
        var tracks: Set<String> = []
        /// The tracks here that some of them go in, by their ids there.
        var into: [String: String] = [:]
        var parts = Set(Taking.Part.allCases)
        /// Lanes that have been ticked or not. The rest come if they're used.
        var lanes: [String: Bool] = [:]
        var replaces = false

        func takes(lane: String, in project: Project) -> Bool {
            lanes[lane] ?? (parts.contains(.markers) && used(in: project).contains(lane))
        }

        private func used(in project: Project) -> Set<String> {
            Set(tracks.flatMap { project.all(.marker, of: .track, $0) }.compactMap { $0[.lane] })
        }

        func taking(from project: Project) -> Taking {
            let used = parts.contains(.markers) ? used(in: project) : []
            return Taking(
                tracks: project.tracksInOrder.filter { tracks.contains($0.id) }.map { .init($0.id, into: into[$0.id]) },
                parts: parts, lanes: Set(project.all(.lane).map(\.id).filter { lanes[$0] ?? used.contains($0) }),
                replaces: replaces)
        }
    }

    private var theirs: Project { other.project }
    private var name: String { other.url.deletingPathExtension().lastPathComponent }
    private var addsAny: Bool { choice.tracks.contains { choice.into[$0] == nil } }
    private var changesAny: Bool { choice.tracks.contains { choice.into[$0] != nil } }

    var body: some View {
        let tracks = theirs.tracksInOrder
        let lanes = theirs.all(.lane).sorted(by: .order)
        let colours = theirs.laneColours
        let taking = choice.taking(from: theirs)
        VStack(alignment: .leading, spacing: 0) {
            Text("Import from \(name)").font(.title2.bold()).lineLimit(1).padding([.horizontal, .top], 20)
            Form {
                if !other.problems.isEmpty {
                    Label(
                        "Some of this project hasn't synced or can't be read, so it may not all be here.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .symbolRenderingMode(.multicolor)
                }
                if !tracks.isEmpty {
                    Section {
                        ForEach(tracks) { row($0) }
                    } header: {
                        HStack {
                            Text("Tracks")
                            Spacer()
                            let isAll = choice.tracks.count == tracks.count
                            Button(isAll ? "None" : "All") { choice.tracks = isAll ? [] : Set(tracks.map(\.id)) }
                                .controlSize(.small)
                        }
                    }
                    Section("What to take") {
                        LazyVGrid(columns: Array(repeating: GridItem(alignment: .leading), count: 3), spacing: 10) {
                            ForEach(Taking.Part.allCases, id: \.self) { part in
                                Toggle(part.name, isOn: takes(part)).disabled(part == .stems && !addsAny)
                            }
                        }
                        .toggleStyle(.checkbox)
                        if changesAny {
                            Toggle(isOn: $choice.replaces) {
                                Text("Replace what's there")
                                Text("Otherwise it's added to it. A beat grid is always replaced.")
                            }
                        }
                    }
                }
                if !lanes.isEmpty {
                    Section {
                        ForEach(lanes) { lane in
                            Toggle(isOn: takes(lane.id)) {
                                Label {
                                    Text(lane[.name] ?? "Untitled")
                                } icon: {
                                    Image(systemName: "circle.fill")
                                        .foregroundStyle(Color(hex: colours[lane.id] ?? Colours.plain))
                                }
                            }
                        }
                    } header: {
                        Text("Lanes")
                    } footer: {
                        Text("Markers go in the lanes of the same name here, and the rest are added.")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .formStyle(.grouped).disabled(isImporting)
            HStack {
                if isImporting {
                    let total = taking.tracks.filter { $0.into == nil }.reduce(into: Set<String>()) {
                        $0.formUnion(theirs.media(of: $1.id))
                    }.count
                    ProgressView(value: Double(min(document.imported ?? 0, total)), total: Double(max(1, total)))
                        .frame(width: 160)
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    if isImporting { document.cancelImport() } else { document.exchange = nil }
                }
                .keyboardShortcut(.cancelAction)
                Button("Import") { take(taking) }.keyboardShortcut(.defaultAction)
                    .disabled(isImporting || !hasAnything(taking))
            }
            .padding(20)
        }
        .frame(width: 540, height: 620).interactiveDismissDisabled(isImporting)
        .onAppear {
            // with only one there's nothing to choose
            if tracks.count == 1 { choice.tracks = [tracks[0].id] }
        }
    }

    private func hasAnything(_ taking: Taking) -> Bool {
        !taking.lanes.isEmpty || taking.tracks.contains { $0.into == nil }
            || !taking.tracks.isEmpty && !taking.parts.subtracting([.stems, .markers]).isEmpty
    }

    private func row(_ track: Item) -> some View {
        HStack {
            Toggle(
                track[.name] ?? "Untitled",
                isOn: Binding(
                    get: { choice.tracks.contains(track.id) },
                    set: { if $0 { choice.tracks.insert(track.id) } else { choice.tracks.remove(track.id) } })
            )
            .toggleStyle(.checkbox).lineLimit(1)
            Spacer(minLength: 12)
            if choice.tracks.contains(track.id) {
                Picker("Where \(track[.name] ?? "it") goes", selection: $choice.into[track.id]) {
                    Text("New track").tag(String?.none)
                    Divider()
                    ForEach(document.project.tracksInOrder) { Text($0[.name] ?? "Untitled").tag(String?.some($0.id)) }
                }
                .labelsHidden().fixedSize()
            }
        }
    }

    private func takes(_ part: Taking.Part) -> Binding<Bool> {
        Binding(
            get: { choice.parts.contains(part) && (part != .stems || addsAny || choice.tracks.isEmpty) },
            set: { if $0 { choice.parts.insert(part) } else { choice.parts.remove(part) } })
    }

    private func takes(_ lane: String) -> Binding<Bool> {
        Binding(get: { choice.takes(lane: lane, in: theirs) }, set: { choice.lanes[lane] = $0 })
    }

    private func take(_ taking: Taking) {
        isImporting = true
        document.take(taking, from: other) { edit in
            isImporting = false
            if edit != nil || document.error != nil { document.exchange = nil }
        }
    }
}

extension ProjectWindow {
    @objc func importFromProject(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "markery") ?? .package]
        panel.message = "Choose the project to import from. It won't be changed."
        panel.prompt = "Choose"
        panel.beginSheetModal(for: window) { [project] answer in
            guard answer == .OK, let url = panel.url else { return }
            // one sheet has to go before the next can come
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                project.offer(project: url)
            }
        }
    }
}
