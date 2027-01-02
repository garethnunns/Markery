import Foundation

public enum ProjectError: Error, Equatable {
    case notAProject
    /// It was made before the format changed.
    case tooOld
    /// Made by a newer Markery: it opens to look at, not to change.
    case readOnly
    case cannotBeWritten
    case mediaIsMissing
    case noSuchTrack
}

/// Something in a project that isn't all there. It's shown, and nothing is
/// ever removed because of it.
public enum ProjectProblem: Hashable, Sendable {
    /// Edits that others made after these have arrived, but these haven't.
    case missingEdits(writer: String, count: Int)
    /// The end of a file hasn't arrived yet.
    case unfinished(file: String)
    case unreadableFile(String)
    case unreadableLine(file: String, line: Int)
}

/// A `.markery` folder, open: what's in it, and the writing of new edits. The
/// format is in docs/format.md.
public final class ProjectFile {
    public static let format = 3
    /// Sync services often send a whole file again when it grows.
    static let largestFile = 1_000_000

    public let url: URL
    public let id: String
    public let canEdit: Bool
    public private(set) var project = Project()
    /// All that have been made, in the order they count in.
    public var edits: [Edit] {
        if !isSorted {
            known.sort { $0.at < $1.at }
            isSorted = true
        }
        return known
    }
    private var known: [Edit] = []
    private var isSorted = true

    /// The person making edits here.
    public var person: String

    /// Where this computer remembers which writer it was, outside the project.
    private let memory: URL
    private let now: () -> Date

    /// What's been read of each writer, and of each file.
    private var writers: [String: (edits: IndexSet, last: Stamp)] = [:]
    private var files: [String: (bytes: Int, lines: Int)] = [:]
    private var unfinished: Set<String> = []
    private var unreadable: Set<ProjectProblem> = []
    private var latest = Stamp(milliseconds: 0, counter: 0, writer: "")

    /// Who we are in the history. Nobody else writes with this name.
    private var writer = UUID().uuidString.lowercased()
    private var file = 1
    private var ownWriters: Set<String> = []

    private struct Step {
        var label: String
        var edit: Edit.Reference
        var back: [Change]
    }
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []

    // MARK: Opening

    /// Makes a new project. It won't replace anything that's already there.
    public static func create(
        at url: URL, name: String, person: String, memory: URL, now: @escaping () -> Date = Date.init
    ) throws -> ProjectFile {
        let id = UUID().uuidString.lowercased()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try Value.object(["format": format.field, "id": id.field]).line()
            .write(to: url.appending(path: "project.json"), options: .atomic)
        let file = try ProjectFile(opening: url, person: person, memory: memory, now: now)
        try file.perform("New project", [Change(new: .project, id: id).setting(.name, name)])
        file.undoSteps = []
        return file
    }

    public init(opening url: URL, person: String, memory: URL, now: @escaping () -> Date = Date.init) throws {
        guard let data = try? Data(contentsOf: url.appending(path: "project.json")),
            case .object(let about) = Value(line: data), let format = about["format"].flatMap(Int.init(field:)),
            let id = about["id"].flatMap(String.init(field:)), UUID(uuidString: id) != nil
        else { throw ProjectError.notAProject }
        guard format >= Self.format else { throw ProjectError.tooOld }
        self.url = url
        self.id = id
        self.person = person
        self.memory = memory
        self.now = now
        canEdit = format <= Self.format
        refresh()
        if canEdit { takeUpWriter() }
        ownWriters = [writer]
    }

    // MARK: Reading

    public var problems: Set<ProjectProblem> {
        var found = unreadable
        for file in unfinished { found.insert(.unfinished(file: file)) }
        for (writer, read) in writers {
            let missing = read.edits.last! - read.edits.count
            if missing > 0 { found.insert(.missingEdits(writer: writer, count: missing)) }
        }
        return found
    }

    /// Reads what's been added to the history since, by anyone. Answers
    /// whether there was anything.
    @discardableResult public func refresh() -> Bool {
        var changed = false
        let history = url.appending(path: "history")
        for writer in names(in: history) {
            let folder = history.appending(path: writer)
            // Any name will do: a sync service may have made a second copy of
            // a file, and an edit in both is only counted once.
            for name in names(in: folder) where name.hasSuffix(".jsonl") {
                if read(folder.appending(path: name), as: "\(writer)/\(name)", writer: writer) { changed = true }
            }
        }
        return changed
    }

    private func names(in folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted()
    }

    private func read(_ file: URL, as name: String, writer: String) -> Bool {
        let data: Data
        var (bytes, lines) = files[name] ?? (0, 0)
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            // A shorter file has been put back from somewhere: start again.
            if try handle.seekToEnd() < bytes { (bytes, lines) = (0, 0) }
            try handle.seek(toOffset: UInt64(bytes))
            data = try handle.readToEnd() ?? Data()
            unreadable.remove(.unreadableFile(name))
        } catch {
            unreadable.insert(.unreadableFile(name))
            return false
        }
        var changed = false
        var start = data.startIndex
        while let end = data[start...].firstIndex(of: UInt8(ascii: "\n")) {
            lines += 1
            if let edit = Edit(line: data[start..<end], writer: writer) {
                if take(edit) { changed = true }
            } else {
                unreadable.insert(.unreadableLine(file: name, line: lines))
            }
            start = data.index(after: end)
        }
        files[name] = (bytes + data.distance(from: data.startIndex, to: start), lines)
        // The rest of a line that's been cut short may still arrive.
        if start < data.endIndex { unfinished.insert(name) } else { unfinished.remove(name) }
        return changed
    }

    private func take(_ edit: Edit) -> Bool {
        var read = writers[edit.at.writer] ?? ([], edit.at)
        guard read.edits.insert(edit.n).inserted else { return false }
        read.last = max(read.last, edit.at)
        writers[edit.at.writer] = read
        latest = max(latest, edit.at)
        project.apply(edit)
        if let last = known.last, last.at > edit.at { isSorted = false }
        known.append(edit)
        return true
    }

    // MARK: Editing

    public var undoLabel: String? { undoSteps.last?.label }
    public var redoLabel: String? { redoSteps.last?.label }

    /// Makes one edit, which is one undo step. All of it happens, or none does
    /// and it throws. Fields that are already as asked are left out, and if
    /// that's all of them there's no edit.
    @discardableResult public func perform(_ label: String, _ changes: [Change]) throws -> Edit? {
        guard let (edit, step) = try commit(label, changes) else { return nil }
        undoSteps.append(step)
        redoSteps = []
        return edit
    }

    /// Says who `person` is, if the project doesn't know yet. It isn't an undo
    /// step, as it's not something anyone did.
    public func introduce(as name: String) throws {
        guard project[person]?[.name] == nil else { return }
        _ = try commit("Join", [Change(new: .person, id: person).setting(.name, name)])
    }

    /// What a new project starts with: a list for its tracks to go in.
    public func start(as name: String) throws {
        try introduce(as: name)
        _ = try commit("New project", [Change(new: .list).setting(.name, "Set List").setting(.order, Order.start(0))])
    }

    /// Undoes the last edit made here, as a new edit. Whatever somebody else
    /// has changed since is left as they made it.
    @discardableResult public func undo() throws -> Edit? { try goBack(&undoSteps, &redoSteps) }

    @discardableResult public func redo() throws -> Edit? { try goBack(&redoSteps, &undoSteps) }

    /// Undoes one edit, whoever made it and whenever, and leaves what's been
    /// changed since. Undoing an undo redoes it.
    @discardableResult public func undo(_ edit: Edit) throws -> Edit? {
        let isUndo = isUndo(edit)
        guard let (made, step) = try commit(edit.label, changes(undoing: edit), undoes: edit.reference) else {
            return nil
        }
        undoSteps.removeAll { $0.edit == edit.reference }
        redoSteps.removeAll { $0.edit == edit.reference }
        if isUndo { undoSteps.append(step) } else { redoSteps.append(step) }
        return made
    }

    private func goBack(_ from: inout [Step], _ to: inout [Step]) throws -> Edit? {
        while let step = from.last {
            let changes = step.back.map { change in
                let fields = project[change.id]?.fields ?? [:]
                return Change(
                    change.id,
                    change.fields.filter { name, _ in fields[name].map { ownWriters.contains($0.at.writer) } ?? true })
            }
            let done = try commit(step.label, changes, undoes: step.edit)
            from.removeLast()
            if let (edit, step) = done {
                to.append(step)
                return edit
            }
        }
        return nil
    }

    private func commit(
        _ label: String, _ changes: [Change], undoes: Edit.Reference? = nil
    ) throws -> (Edit, Step)? {
        guard canEdit else { throw ProjectError.readOnly }
        var order: [String] = []
        var wanted: [String: [String: Value]] = [:]
        for change in changes {
            if wanted[change.id] == nil { order.append(change.id) }
            wanted[change.id, default: [:]].merge(change.fields) { _, last in last }
        }
        var set: [Change] = []
        var back: [Change] = []
        for id in order {
            let item = project[id]
            let fields = wanted[id]!.filter { name, value in value != item?.fields[name]?.value ?? .null }
            if fields.isEmpty { continue }
            set.append(Change(id, fields))
            // Something new is undone by removing it, so that it can be redone.
            back.append(
                item.map { item in
                    Change(
                        id, Dictionary(uniqueKeysWithValues: fields.keys.map { ($0, item.fields[$0]?.value ?? .null) }))
                } ?? .remove(id))
        }
        if set.isEmpty { return nil }

        let edit = try append { n, stamp in
            Edit(n: n, at: stamp, by: self.person, label: label, undoes: undoes, set: set)
        }
        _ = take(edit)
        return (edit, Step(label: label, edit: edit.reference, back: back))
    }

    // MARK: Writing

    private func append(_ make: (Int, Stamp) -> Edit) throws -> Edit {
        // Never before an edit we've seen, even if a clock is wrong.
        let clock = Int64(now().timeIntervalSince1970 * 1000)
        let ahead = clock > latest.milliseconds
        let stamp = Stamp(
            milliseconds: ahead ? clock : latest.milliseconds, counter: ahead ? 0 : latest.counter + 1, writer: writer)
        let edit = make((writers[writer]?.edits.last ?? 0) + 1, stamp)
        let line = try edit.line()

        // Without this a drive that has gone away would be made again as an
        // empty folder.
        guard FileManager.default.fileExists(atPath: url.appending(path: "project.json").path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        if (files[name(of: file)]?.bytes ?? 0) >= Self.largestFile { file += 1 }
        let name = name(of: file)
        let path = url.appending(path: "history/\(name)")
        do {
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            let descriptor = open(path.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
            guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            let expected = files[name]?.bytes ?? 0
            guard try handle.seekToEnd() == UInt64(expected) else { throw CocoaError(.fileWriteUnknown) }
            try handle.write(contentsOf: line)
            files[name] = (expected + line.count, (files[name]?.lines ?? 0) + 1)
        } catch {
            // There may be half a line there now, or somebody else's. Leave it
            // be, and carry on as a new writer.
            becomeNewWriter()
            throw error
        }
        return edit
    }

    private func name(of file: Int) -> String {
        let number = String(file)
        return "\(writer)/\(String(repeating: "0", count: max(0, 4 - number.count)))\(number).jsonl"
    }

    private func becomeNewWriter() {
        writer = UUID().uuidString.lowercased()
        file = 1
        ownWriters.insert(writer)
    }

    // MARK: Who we are

    private struct Remembered: Codable {
        var writer: String
        var file: Int
        var n: Int
        var milliseconds: Int64
        var counter: Int64
    }

    private var remembered: URL { memory.appending(path: "\(id).json") }

    /// Carries on as the writer this computer last was, if the history ends
    /// where it left it. It doesn't after a backup is put back, and a copy of
    /// the project that's open as well finds the note already taken.
    private func takeUpWriter() {
        let taken = memory.appending(path: "\(UUID().uuidString).taken")
        guard (try? FileManager.default.moveItem(at: remembered, to: taken)) != nil else { return }
        defer { try? FileManager.default.removeItem(at: taken) }
        guard let data = try? Data(contentsOf: taken),
            let last = try? JSONDecoder().decode(Remembered.self, from: data), let read = writers[last.writer],
            read.edits.count == last.n, read.edits.last == last.n,
            read.last == Stamp(milliseconds: last.milliseconds, counter: last.counter, writer: last.writer)
        else { return }
        writer = last.writer
        file = last.file
        if files[name(of: file)] == nil || unfinished.contains(name(of: file)) { becomeNewWriter() }
    }

    /// Leaves a note of who we were, for next time. Without it (after a
    /// crash, say) the next edits are by a new writer, which does no harm.
    public func close() {
        guard canEdit, let read = writers[writer] else { return }
        let note = Remembered(
            writer: writer, file: file, n: read.edits.last!, milliseconds: read.last.milliseconds,
            counter: read.last.counter)
        try? FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(note).write(to: remembered, options: .atomic)
        becomeNewWriter()
    }
}
