import AppKit
import MarkeryModel
import SwiftUI
import UniformTypeIdentifiers

/// One of the files a project's tracks play, wherever it is.
struct MediaRow: Identifiable, Equatable {
    enum Place: Equatable { case copied, linked, online, changed, missing }

    let item: Item
    let place: Place
    /// Where it is, or was.
    let url: URL?
    /// The tracks it's in, by name. None if they've been removed.
    let tracks: [String]

    static func == (one: MediaRow, other: MediaRow) -> Bool {
        (one.id, one.place, one.url, one.tracks) == (other.id, other.place, other.url, other.tracks)
    }

    var id: String { item.id }
    var name: String { item[.name] ?? "Untitled" }
    var size: Int { item[.size] ?? 0 }
    var used: String { tracks.isEmpty ? "Nothing" : tracks.formatted(.list(type: .and, width: .narrow)) }
    /// It could be copied into the project.
    var canCollect: Bool { place == .linked || place == .online }
    var isLost: Bool { place == .missing || place == .changed }

    var says: String {
        switch place {
        case .copied: "In the project"
        case .linked: "Linked"
        case .online: "Linked, not downloaded"
        case .changed: "Changed"
        case .missing: "Missing"
        }
    }
    var icon: String {
        switch place {
        case .copied: "checkmark.circle"
        case .linked: "link"
        case .online: "icloud.and.arrow.down"
        case .changed, .missing: "exclamationmark.triangle.fill"
        }
    }
}

extension Document {
    /// All the project's media, by name.
    func mediaRows() -> [MediaRow] {
        var used: [String: Set<String>] = [:]
        for clip in project.all(.clip) {
            guard let media = clip[.media], let stem = clip[.stem].flatMap({ project[$0] }), !stem.isRemoved,
                let track = stem[.track].flatMap({ project[$0] }), !track.isRemoved
            else { continue }
            used[media, default: []].insert(track[.name] ?? "Untitled")
        }
        return project.all(.media).map { item in
            let (state, link) = (state(of: item), linked(item))
            let place: MediaRow.Place
            let url: URL?
            switch state {
            case .found(let file):
                (place, url) = (file != link ? .copied : Self.isOnline(file) ? .online : .linked, file)
            case .changed(let file): (place, url) = (.changed, file)
            case .missing: (place, url) = (.missing, link)
            }
            return MediaRow(item: item, place: place, url: url, tracks: (used[item.id] ?? []).sorted())
        }.sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    /// Whether only its name and size are on this Mac, as Dropbox, Google Drive
    /// and iCloud can do. Asking doesn't download it.
    nonisolated static func isOnline(_ url: URL) -> Bool {
        var about = stat()
        return lstat(url.path, &about) == 0 && about.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// How much more room copying these in would take: none for one on the
    /// project's own disk, as the Mac shares it.
    func room(for rows: [MediaRow]) -> Int {
        let volume = { (url: URL) in
            (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        let own = volume(url)
        return rows.filter { row in row.url.map { volume($0) != own } ?? true }.reduce(0) { $0 + $1.size }
    }

    /// Copies linked files into the project, as one step. What's done by the
    /// time it's stopped stays done.
    func collect(_ rows: [MediaRow], then: @escaping @MainActor (Edit?) -> Void = { _ in }) {
        let wanted = rows.filter(\.canCollect).map(\.item)
        guard canEdit, !isImporting, !wanted.isEmpty else { return then(nil) }
        let free =
            (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        let room = room(for: rows.filter(\.canCollect))
        if let free, Int64(room) > free {
            error =
                "There isn't enough room on the project's disk: it needs \(room.formatted(.byteCount(style: .file))) and has \(free.formatted(.byteCount(style: .file)))."
            return then(nil)
        }
        importing(
            { [weak self] file, _, progress in
                var changes: [Change] = []
                var failed: [String] = []
                for (place, media) in wanted.enumerated() {
                    do {
                        try progress(place)
                        changes.append(try file.collect(media))
                    } catch is CancellationError {
                        break
                    } catch { failed.append(media[.name] ?? "Untitled") }
                }
                if !failed.isEmpty {
                    let names = failed.formatted(.list(type: .and))
                    await MainActor.run { [weak self] in self?.error = "Couldn't copy \(names)." }
                }
                guard !changes.isEmpty else { return nil }
                let name = changes.count == 1 ? wanted.first { $0.id == changes[0].id }?[.name] : nil
                return try file.perform("Copy \(name ?? "\(changes.count) files") into the project", changes)
            }, then: then)
    }

    /// Links to a file that has moved, if it's the same one.
    func relink(_ row: MediaRow, to file: URL) {
        do {
            guard let change = try relinked(row.item, to: file) else {
                error =
                    "\(file.lastPathComponent) isn't the file that was imported. To use it instead, add it as a new version of the track."
                return
            }
            edit("Find \(row.name)", [change])
        } catch { self.error = Self.say(error) }
    }

    /// The same for all that are missing, from one folder and the ones in it. It
    /// goes by name and size first, so that only likely ones are read.
    func relink(_ rows: [MediaRow], in folder: URL) {
        let lost = rows.filter(\.isLost)
        let inside = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var changes: [String: Change] = [:]
        for case let file as URL in inside ?? .init() {
            for row in lost where changes[row.id] == nil && row.name == file.lastPathComponent {
                guard (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == row.size,
                    !Self.isOnline(file), let change = try? relinked(row.item, to: file)
                else { continue }
                changes[row.id] = change
            }
        }
        guard !changes.isEmpty else {
            error = "None of the missing files are in \(folder.lastPathComponent)."
            return
        }
        edit(changes.count == 1 ? "Find a file" : "Find \(changes.count) files", lost.compactMap { changes[$0.id] })
    }
}

/// All of a project's media, where it is, and what to do about it.
struct MediaList: View {
    enum Filter: String, CaseIterable {
        case all = "All"
        case linked = "Linked"
        case missing = "Missing"
    }

    let document: Document
    @State private var rows: [MediaRow] = []
    @State private var chosen: Set<String> = []
    @State private var filter = Filter.all
    @State private var order = Self.lastOrder
    @State private var asked: [MediaRow]?

    private static let columns: [(name: String, order: KeyPathComparator<MediaRow>)] = [
        ("used", .init(\.used, comparator: .localizedStandard)),
        ("name", .init(\.name, comparator: .localizedStandard)),
        ("size", .init(\.size)), ("where", .init(\.says)),
    ]
    /// As it was left, or a track at a time.
    private static var lastOrder: [KeyPathComparator<MediaRow>] {
        get {
            let last = UserDefaults.standard.string(forKey: "mediaOrder") ?? "used"
            var first = (columns.first { last.hasPrefix($0.name) } ?? columns[0]).order
            first.order = last.hasSuffix("-") ? .reverse : .forward
            return [first] + columns[...1].map(\.order).filter { $0.keyPath != first.keyPath }
        }
        set {
            guard let first = newValue.first, let column = columns.first(where: { $0.order.keyPath == first.keyPath })
            else { return }
            UserDefaults.standard.set(column.name + (first.order == .reverse ? "-" : ""), forKey: "mediaOrder")
        }
    }

    private var shown: [MediaRow] {
        rows.filter { filter == .all || (filter == .linked ? $0.canCollect : $0.isLost) }.sorted(using: order)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if rows.contains(where: \.isLost) {
                    Button("Look in a Folder…") { choose(folder: true) { document.relink(rows, in: $0) } }
                        .disabled(!document.canEdit).help("Find the missing files in a folder")
                }
                Button("Copy All In…") { asked = rows.filter(\.canCollect) }
                    .disabled(!document.canEdit || document.isImporting || !rows.contains(where: \.canCollect))
                    .help("Copy the linked files into the project")
            }
            .padding(10)
            Divider()
            table
            Divider()
            HStack {
                if let shrinking = document.shrinking {
                    ShrinkingProgress(document: document, shrinking: shrinking)
                } else if let done = document.imported {
                    ProgressView().controlSize(.small)
                    Text("Copying, \(done) done")
                    Spacer()
                    Button("Stop") { document.cancelImport() }.controlSize(.small)
                } else {
                    Text(summary).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .font(.callout).padding(.horizontal, 10).frame(height: 32)
        }
        .onChange(of: document.history.count, initial: true) { read() }
        .onChange(of: order) { Self.lastOrder = order }
        .task {
            // files come and go without the project changing
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if !document.isImporting { read() }
            }
        }
        .alert("Copy into the project?", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } })) {
            Button("Copy") { document.collect(asked ?? []) }
            if let asked, asked.contains(where: \.item.isVideo) {
                Button("Copy, with Video at 1080p") {
                    let (videos, rest) = (asked.filter(\.item.isVideo), asked.filter { !$0.item.isVideo })
                    document.collect(rest)
                    document.shrink(videos.map(\.item), to: .large)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(question(asked ?? []))
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { document.error != nil }, set: { if !$0 { document.error = nil } })
        ) {
        } message: {
            Text(document.error ?? "")
        }
    }

    private var table: some View {
        Table(shown, selection: $chosen, sortOrder: $order) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                Label(row.name, systemImage: row.item.isVideo ? "film" : "waveform").help(row.url?.path ?? row.name)
            }
            .width(min: 140, ideal: 240)
            TableColumn("Used In", value: \.used, comparator: .localizedStandard) { row in
                Text(row.used).foregroundStyle(row.tracks.isEmpty ? .secondary : .primary).help(row.used)
            }
            .width(min: 80, ideal: 170)
            TableColumn("Size", value: \.size) { row in
                Text(row.size.formatted(.byteCount(style: .file))).monospacedDigit()
            }
            .width(min: 60, ideal: 80)
            TableColumn("Where", value: \.says) { row in
                Label(row.says, systemImage: row.icon).foregroundStyle(
                    row.isLost ? Color(hex: Colours.warning) : .primary
                )
                .help(row.url?.path ?? "")
            }
            .width(min: 100, ideal: 170)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            let these = rows.filter { ids.contains($0.id) }
            Button("Show in Finder") { reveal(these) }.disabled(
                !these.contains { $0.url != nil && $0.place != .missing })
            Button("Copy Into the Project") { asked = these.filter(\.canCollect) }
                .disabled(!document.canEdit || document.isImporting || !these.contains(where: \.canCollect))
            if these.contains(where: { $0.item.isVideo && $0.canCollect }) {
                ForEach(VideoSize.allCases, id: \.self) { size in
                    Button("Copy In at \(size.name)") {
                        document.shrink(these.filter { $0.item.isVideo && $0.canCollect }.map(\.item), to: size)
                    }
                }
                .disabled(!document.canEdit)
            }
            Button("Find File…") {
                if let row = these.first { choose(folder: false) { document.relink(row, to: $0) } }
            }
            .disabled(!document.canEdit || these.count != 1 || !these[0].isLost)
        } primaryAction: { ids in
            reveal(rows.filter { ids.contains($0.id) })
        }
        .overlay {
            if shown.isEmpty {
                Text(
                    rows.isEmpty
                        ? "Nothing has been imported yet"
                        : filter == .linked ? "Nothing is linked" : "Nothing is missing"
                )
                .foregroundStyle(.secondary)
            }
        }
    }

    private var summary: String {
        let size = { (rows: [MediaRow]) in rows.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file)) }
        let (copied, linked) = (rows.filter { $0.place == .copied }, rows.filter(\.canCollect))
        let lost = rows.count(where: \.isLost)
        return [
            "\(copied.count) in the project (\(size(copied)))",
            linked.isEmpty ? nil : "\(linked.count) linked (\(size(linked)))",
            lost == 0 ? nil : "\(lost) missing or changed",
        ].compactMap { $0 }.joined(separator: ", ")
    }

    private func question(_ rows: [MediaRow]) -> String {
        let room = document.room(for: rows)
        let online = rows.filter { $0.place == .online }.reduce(0) { $0 + $1.size }
        return [
            rows.count == 1
                ? "\(rows[0].name) stays where it is too." : "\(rows.count) files. They stay where they are too.",
            room == 0
                ? "They're on the project's disk, so it takes no more room."
                : "It takes \(room.formatted(.byteCount(style: .file))) more room.",
            online == 0 ? nil : "\(online.formatted(.byteCount(style: .file))) is downloaded first.",
        ].compactMap { $0 }.joined(separator: " ")
    }

    private func read() {
        let new = document.mediaRows()
        if new != rows { rows = new }
    }

    private func reveal(_ rows: [MediaRow]) {
        let there = rows.filter { $0.place != .missing }.compactMap(\.url)
        if !there.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(there) }
    }

    private func choose(folder: Bool, then: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles) = (folder, !folder)
        if !folder { panel.allowedContentTypes = [.audiovisualContent] }
        panel.prompt = folder ? "Look Here" : "Use"
        if panel.runModal() == .OK, let url = panel.url { then(url) }
    }
}
