import AppKit
import MarkeryEngine
import MarkeryModel
import Observation

/// One open project: what its window shows, and all the changes it can make.
@MainActor @Observable final class Document {
    struct Row: Identifiable {
        /// The list item's, as a song can be in a list twice, or the song's own.
        let id: String
        let song: Item
    }

    struct Stem: Identifiable {
        let track: Item
        let type: Item?
        let media: Item?
        let state: ProjectFile.MediaState

        var id: String { track.id }
        var name: String { track[.name] ?? "Untitled" }
        var icon: String { type?[.icon] ?? "waveform" }
        var colour: String { type?[.colour] ?? Colours.plain }
        var url: URL? { if case .found(let url) = state { url } else { nil } }
        var isMuted: Bool { track[.muted] == true }
        var isSolo: Bool { track[.solo] == true }
        var gain: Double { track[.gain] ?? 1 }
        /// The first of its pair of outputs, from 0.
        var output: Int { max(0, (track[.output].flatMap(Int.init) ?? 1) - 1) }
    }

    let url: URL
    private(set) var project: Project
    private(set) var problems: Set<ProjectProblem>
    private(set) var stems: [Stem] = []
    private(set) var peaks: [URL: Peaks] = [:]
    let transport: Transport

    var selection: String? { didSet { if selection != oldValue { songChanged() } } }
    var error: String?

    /// Looking through files that were dropped, before the plan is shown.
    private(set) var isScanning = false
    var plan: ImportPlan?
    private(set) var unreadable: [URL] = []
    /// How many files are done, while an import is happening.
    private(set) var imported: Int?

    /// Only touched on the main thread, apart from an import, and then nothing
    /// here touches it until that's finished.
    @ObservationIgnored private nonisolated(unsafe) let file: ProjectFile
    @ObservationIgnored private var importing: Task<Void, Never>?

    init(_ file: ProjectFile, transport: Transport = Transport()) {
        self.file = file
        self.transport = transport
        url = file.url
        project = file.project
        problems = file.problems
        selection = lists.lazy.flatMap { self.rows(in: $0) }.first?.id ?? loose.first?.id
        songChanged()
    }

    var name: String { url.deletingPathExtension().lastPathComponent }
    var canEdit: Bool { file.canEdit }
    var isImporting: Bool { imported != nil }

    func close() {
        transport.close()
        // An import that's still going has the file to itself. Without the
        // note close leaves, the next edits are by a new writer: no harm done.
        if isImporting { importing?.cancel() } else { file.close() }
    }

    // MARK: Songs

    var lists: [Item] { project.all(.list).sorted(by: .order) }

    func rows(in list: Item) -> [Row] {
        project.all(.item, of: .list, list.id).sorted(by: .order).compactMap { item in
            guard let song = item[.song].flatMap({ project[$0] }), song.kind == .song, !song.isRemoved else {
                return nil
            }
            return Row(id: item.id, song: song)
        }
    }

    /// Songs in no list.
    var loose: [Row] {
        let listed = Set(lists.flatMap { rows(in: $0) }.map(\.song.id))
        return project.all(.song).filter { !listed.contains($0.id) }.sorted(by: .name).map { Row(id: $0.id, song: $0) }
    }

    /// The song that's chosen.
    var song: Item? { selection.flatMap(song(of:)) }

    func song(of row: String) -> Item? {
        let item = project[row]
        let song = item?.kind == .item ? item?[.song].flatMap { project[$0] } : item
        return song?.isRemoved == false && item?.isRemoved == false ? song : nil
    }

    func rename(_ item: Item, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        edit("Rename \(item[.name] ?? "")", [Change(item.id).setting(.name, name)])
    }

    func remove(_ item: Item) { edit("Remove \(item[.name] ?? "")", [.remove(item.id)]) }

    func move(_ from: IndexSet, to place: Int, in list: Item) {
        var rows = rows(in: list)
        let moved = Set(from.map { rows[$0].id })
        rows.move(fromOffsets: from, toOffset: place)
        guard let first = rows.firstIndex(where: { moved.contains($0.id) }) else { return }
        let order = { (row: Row) in self.project[row.id]?[.order] }
        var last = first > 0 ? order(rows[first - 1]) : nil
        let next = first + moved.count < rows.count ? order(rows[first + moved.count]) : nil
        var changes: [Change] = []
        for row in rows[first..<(first + moved.count)] {
            last = Order.between(last, next)
            changes.append(Change(row.id).setting(.order, last))
        }
        edit(moved.count == 1 ? "Move \(rows[first].song[.name] ?? "")" : "Move \(moved.count) songs", changes)
    }

    // MARK: Stems

    /// How long the song is, in seconds, going by what's been read of it.
    var length: Double {
        max(transport.length, stems.compactMap { $0.media?[.length]?.seconds }.max() ?? 0)
    }

    func set<T: FieldValue>(_ field: Field<T>, _ value: T?, of stem: Stem, _ label: String) {
        edit("\(label) \(stem.name)", [Change(stem.id).setting(field, value)])
    }

    func setType(_ type: StemType?, of stem: Stem) {
        var changes = [Change(stem.id).setting(.stemType, type?.id)]
        if let type, project[type.id] == nil { changes.append(type.change) }
        edit("Change type of \(stem.name)", changes)
    }

    /// Reads a stem's waveform, if it hasn't been.
    func readPeaks(_ url: URL) async {
        guard peaks[url] == nil, let read = try? await Peaks.read(url) else { return }
        peaks[url] = read
    }

    private func songChanged() {
        let song = song
        stems =
            song.map { song in
                let clips = Dictionary(
                    project.all(.clip, of: .version, song[.version] ?? "").map { ($0[.track], $0) }
                ) { first, _ in first }
                // Clips all play from the start of the song: nothing makes any
                // other kind yet.
                return project.all(.track, of: .song, song.id).sorted(by: .order).map { track in
                    let media = clips[track.id]?[.media].flatMap { project[$0] }
                    return Stem(
                        track: track, type: track[.stemType].flatMap { project[$0] }, media: media,
                        state: media.map(file.find) ?? .missing)
                }
            } ?? []
        transport.load(stems, song: song?.id)
    }

    // MARK: Changes

    var undoLabel: String? { isImporting ? nil : file.undoLabel }
    var redoLabel: String? { isImporting ? nil : file.redoLabel }

    func undo() { change { _ = try file.undo() } }
    func redo() { change { _ = try file.redo() } }

    private func edit(_ label: String, _ changes: [Change]) {
        change {
            try file.introduce(as: NSFullUserName())
            _ = try file.perform(label, changes)
        }
    }

    private func change(_ body: () throws -> Void) {
        guard !isImporting else { return }
        do { try body() } catch { self.error = Self.say(error) }
        update()
    }

    /// Reads what others have added, and looks again for media that was
    /// missing.
    func refresh() {
        guard !isImporting else { return }
        file.refresh()
        transport.refreshDevices()
        update()
    }

    private func update() {
        project = file.project
        problems = file.problems
        songChanged()
    }

    static func say(_ error: Error) -> String {
        switch error as? ProjectError {
        case .notAProject: "This isn't a Markery project, or part of it is missing."
        case .readOnly: "This project was made with a newer Markery, so it can't be changed here."
        case .cannotBeWritten: "The change couldn't be saved."
        case .mediaIsMissing: "The file couldn't be found."
        case .noSuchSong: "The song has been removed."
        case nil: error.localizedDescription
        }
    }

    // MARK: Importing

    /// Looks through files and folders, then shows what they'd add. With a
    /// song, they're taken to be its stems.
    func offer(_ urls: [URL], to song: Item? = nil) {
        guard !isScanning, !isImporting, plan == nil, !urls.isEmpty else { return }
        guard canEdit else {
            error = Self.say(ProjectError.readOnly)
            return
        }
        isScanning = true
        Task {
            let scan = await MediaScan(urls)
            isScanning = false
            guard !scan.files.isEmpty else {
                error = "There's no audio or video in \(urls.count == 1 ? urls[0].lastPathComponent : "those files")."
                return
            }
            var plan = ImportPlan(files: scan.files)
            if let song {
                plan.join()
                plan.songs[0].existing = song.id
            }
            unreadable = scan.unreadable
            self.plan = plan
        }
    }

    func performImport() {
        guard let plan, !isImporting else { return }
        imported = 0
        let list = lists.first?.id
        let before = Set(project.all(.song).map(\.id))
        let person = NSFullUserName()
        importing = Task {
            nonisolated(unsafe) let file = file
            let finished = { @MainActor @Sendable (done: Int) in if self.imported != nil { self.imported = done } }
            let work = Task.detached { () -> Result<Void, Error> in
                Result {
                    try file.introduce(as: person)
                    _ = try file.perform(plan, into: list) { done in
                        try Task.checkCancellation()
                        Task { await finished(done) }
                    }
                }
            }
            let result = await work.cancellable()
            imported = nil
            importing = nil
            self.plan = nil
            update()
            switch result {
            case .success:
                let rows: [Row] = lists.flatMap { self.rows(in: $0) } + loose
                let added =
                    rows.first { !before.contains($0.song.id) }
                    ?? rows.first { $0.song.id == plan.songs.first?.existing }
                if let added { selection = added.id }
            case .failure(let error) where !(error is CancellationError): self.error = Self.say(error)
            case .failure: break
            }
        }
    }

    func cancelImport() { if isImporting { importing?.cancel() } else { plan = nil } }
}

extension Task where Failure == Never {
    /// The value, cancelling this when the task waiting for it is cancelled.
    func cancellable() async -> Success {
        await withTaskCancellationHandler {
            await value
        } onCancel: {
            cancel()
        }
    }
}
