import MarkeryModel
import SwiftUI

extension Document {
    /// Shows the project as an edit left it, to look at and play, or as it is
    /// now with nil. Nothing's changed by looking.
    func look(at edit: Edit?) {
        guard !isImporting else { return }
        show(past: edit == history.last ? nil : edit)
        guard looking == nil else { return }
        // what was waiting to be done
        splitNext()
        transcribeNext()
    }

    /// For something that's been working away, and has an edit to make.
    func returnToNow() { if looking != nil { look(at: nil) } }

    /// Makes the project as it was after an edit, or only the track that's
    /// chosen.
    func goBack(to edit: Edit, onlyTrack: Bool) {
        let track = track?.id
        returnToNow()
        changeHistory { try $0.goBack(to: edit, track: onlyTrack ? track : nil) }
    }

    /// Undoes one edit, or redoes one that's been undone, and leaves what's
    /// been done since.
    func undo(_ past: PastEdit) {
        returnToNow()
        changeHistory { file in
            let edit = try file.undo(past.last)
            if edit == nil { self.error = "All of it has been changed since, so there's nothing left to undo." }
            return edit
        }
    }

    func name(of person: String) -> String { project[person]?[.name] ?? "Somebody" }
}

/// An edit in the list, with what became of it.
struct PastEdit: Identifiable {
    enum Way { case done, undo, redo }
    let edit: Edit
    var way = Way.done
    /// It has been undone, and not redone.
    var isUndone = false
    /// The same of what it undid or redid.
    var isOff = false
    /// The newest undo or redo of it, or itself. Undoing that is what changes
    /// whether it's done.
    var last: Edit

    init(edit: Edit) { (self.edit, last) = (edit, edit) }

    var id: Edit.Reference { edit.reference }
    var label: String {
        let label = edit.label.isEmpty ? "Change" : edit.label
        return switch way {
        case .done: label
        case .undo: "Undo \(label)"
        case .redo: "Redo \(label)"
        }
    }

    /// The newest first.
    static func all(_ edits: [Edit]) -> [PastEdit] {
        var all = edits.map { PastEdit(edit: $0) }
        let places = Dictionary(all.indices.map { (all[$0].id, $0) }) { first, _ in first }
        // an undo is before its redo, so each is worked out from the last
        for place in all.indices {
            guard let of = all[place].edit.undoes.flatMap({ places[$0] }), of < place else { continue }
            all[place].way = all[of].way == .undo ? .redo : .undo
            var first = of
            while let earlier = all[first].edit.undoes.flatMap({ places[$0] }), earlier < first { first = earlier }
            all[first].isUndone = all[place].way == .undo
            all[first].last = all[place].edit
        }
        // the undos and redos say the same as what they're of
        for place in all.indices where all[place].way != .done {
            var first = place
            while let earlier = all[first].edit.undoes.flatMap({ places[$0] }), earlier < first { first = earlier }
            (all[place].last, all[place].isOff) = (all[first].last, all[first].isUndone)
        }
        for place in all.indices where all[place].way == .done { all[place].isOff = all[place].isUndone }
        return all.reversed()
    }
}

/// What an edit did, in words.
struct EditDetails {
    var lines: [String] = []

    /// `before` is what was there of the things it changed.
    init(_ edit: Edit, before: (String) -> Item?, after: Project) {
        var added: [(kind: Kind, line: String)] = []
        for change in edit.set {
            guard let item = after[change.id], let kind = item.kind, let noun = Self.nouns[kind] else { continue }
            let name = Self.name(of: item, in: after)
            let what = name.isEmpty ? noun : "\(noun) \(name)"
            let was = before(change.id)
            if item.isRemoved {
                if was?.isRemoved != true { lines.append("Removed \(what)") }
            } else if was == nil {
                added.append(
                    (kind, "Added \(what)" + (item[.time].map { " at \(clock($0.seconds, places: 1))" } ?? "")))
            } else if was?.isRemoved == true {
                lines.append("Put back \(what)")
            } else {
                let changed = change.fields.keys.sorted().compactMap { field -> String? in
                    guard let words = Self.fields[field] else { return nil }
                    let old = was.flatMap { Self.text(field, of: $0, in: after) }
                    let new = Self.text(field, of: item, in: after)
                    guard old != nil || new != nil else { return words }
                    return "\(words) \(old ?? "none") to \(new ?? "none")"
                }
                if !changed.isEmpty {
                    lines.append(
                        "\(what.prefix(1).uppercased() + what.dropFirst()): \(changed.joined(separator: ", "))")
                }
            }
        }
        for (kind, all) in Dictionary(grouping: added, by: \.kind).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            lines += all.count > 6 ? ["Added \(all.count) \(Self.nouns[kind]!)s"] : all.map(\.line)
        }
    }

    /// What's left out is told by the rest: a stem's file is added with it.
    private static let nouns: [Kind: String] = [
        .project: "project", .list: "list", .item: "place in a list", .track: "track", .version: "version",
        .stem: "stem", .stemType: "stem type", .lane: "lane", .marker: "marker", .section: "section",
        .tempo: "tempo", .note: "note", .lyric: "line", .pattern: "pattern",
        .point: "point",
    ]
    private static let fields: [String: String] = [
        "name": "name", "artist": "artist", "key": "key", "order": "moved", "below": "moved", "colour": "colour",
        "text": "words", "note": "note", "number": "number", "startTimecode": "start", "output": "output",
        "sends": "cue", "track": "track", "lane": "lane", "stemType": "type", "version": "version", "time": "time",
        "length": "length", "bpm": "tempo", "beats": "beats", "unit": "beat", "ramp": "ramp", "gain": "level",
        "trim": "trim",
        "muted": "mute", "solo": "solo", "done": "done", "frameRate": "frame rate",
        "fadeIn": "fade in", "fadeOut": "fade out", "linear": "linear", "holds": "what it holds", "value": "level",
        "handleIn": "curve", "handleOut": "curve", "end": "end",
    ]

    private static func name(of item: Item, in project: Project) -> String {
        let name = item[.name] ?? item[.text] ?? item[.number] ?? ""
        if name.isEmpty, item.kind == .item { return item[.track].flatMap { project[$0]?[.name] } ?? "" }
        return name.count > 40 ? "\(name.prefix(40))…" : name
    }

    private static func fade(_ length: FadeLength) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
        return switch length {
        case .beats(let count): "\(count.formatted(style)) \(count == 1 ? "beat" : "beats")"
        case .time(let time): "\(time.seconds.formatted(style)) s"
        }
    }

    private static func text(_ field: String, of item: Item, in project: Project) -> String? {
        switch field {
        case "time": item[.time].map { clock($0.seconds, places: 1) }
        case "length": item[.length].map { clock($0.seconds, places: 1) }
        case "value": item[.value].map { CurveView.percent($0) }
        case "bpm": item[.bpm].map { $0.formatted(.number.precision(.fractionLength(0...2))) }
        case "gain": Fader.text(item[.gain] ?? 1) + " dB"
        case "trim": Fader.text(item[.trim] ?? 1) + " dB"
        case "beats": item[.beats].map(String.init)
        case "unit": item[.unit].map(String.init)
        case "muted": item[.muted] == true ? "on" : "off"
        case "solo": item[.solo] == true ? "on" : "off"
        case "done": item[.done] == true ? "on" : "off"
        case "ramp": item[.ramp] == true ? "on" : "off"
        case "linear": item[.linear] == true ? "on" : "off"
        case "fadeIn": item[.fadeIn].map(fade)
        case "fadeOut": item[.fadeOut].map(fade)
        case "frameRate": item[.frameRate].map { "\($0)" }
        case "lane": item[.lane].flatMap { project[$0]?[.name] }
        case "stemType": item[.stemType].flatMap { project[$0]?[.name] }
        case "track": item[.track].flatMap { project[$0]?[.name] }
        case "version": item[.version].flatMap { project[$0]?[.name] }
        case "name": item[.name]
        case "artist": item[.artist]
        case "key": item[.key]
        case "text": item[.text]
        case "number": item[.number]
        case "startTimecode": item[.startTimecode]
        case "output": item[.output]
        case "grandMA3Name": item[.deskName]
        case "grandMA3Short": item[.deskShort]
        case "grandMA3Page": item[.deskPage].map(String.init)
        case "grandMA3Sequence": item[.deskSequence].map(String.init)
        default: nil
        }
    }
}

/// A line for each edit that says what it did, so that two called the same can
/// be told apart. Goes through the history once, and then only what's new.
struct EditSummaries {
    private var project = Project()
    private var last: Edit?
    private var count = 0
    private var lines: [Edit.Reference: String] = [:]

    mutating func read(_ edits: [Edit]) {
        // somebody else's can arrive earlier than what's been read
        if count > edits.count || (count > 0 && edits[count - 1] != last) { self = EditSummaries() }
        for edit in edits[count...] {
            let before = Dictionary(edit.set.compactMap { change in project[change.id].map { (change.id, $0) } }) { $1 }
            project.apply(edit)
            let all = EditDetails(edit, before: { before[$0] }, after: project).lines
            if let first = all.first {
                lines[edit.reference] = all.count > 1 ? "\(first), and \(all.count - 1) more" : first
            }
        }
        (count, last) = (edits.count, edits.last)
    }

    subscript(edit: Edit) -> String? { lines[edit.reference] }
}

/// All that's been done to the project, by whom and when.
struct HistoryPanel: View {
    let document: Document
    @State private var search = ""
    @State private var isOnlyTrack = false
    @State private var shown = 200

    var body: some View {
        let every = PastEdit.all(document.history)
        let all = every.filter(isWanted)
        let days = Dictionary(grouping: all.prefix(shown)) { Calendar.current.startOfDay(for: $0.edit.at.date) }
        VStack(spacing: 0) {
            HStack {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder)
                Toggle("This Track", isOn: $isOnlyTrack).toggleStyle(.button).disabled(document.track == nil)
            }
            .controlSize(.small).padding(8)
            Divider()
            if all.isEmpty {
                ContentUnavailableView("Nothing Found", systemImage: "clock.arrow.circlepath")
            } else {
                List {
                    ForEach(days.keys.sorted(by: >), id: \.self) { day in
                        Section(day.formatted(date: .complete, time: .omitted)) {
                            ForEach(days[day]!) { HistoryRow(document: document, past: $0) }
                        }
                    }
                    if all.count > shown {
                        Button("Show Earlier") { shown += 500 }.buttonStyle(.link)
                    }
                }
            }
            if let edit = document.looking, let past = every.first(where: { $0.edit == edit }) {
                Divider()
                HistoryDetails(document: document, past: past)
            }
        }
    }

    private func isWanted(_ past: PastEdit) -> Bool {
        if isOnlyTrack, let track = document.track?.id,
            !past.edit.set.contains(where: { document.project.track(of: $0.id) == track })
        {
            return false
        }
        return search.isEmpty || past.label.localizedCaseInsensitiveContains(search)
            || document.name(of: past.edit.by).localizedCaseInsensitiveContains(search)
    }
}

private struct HistoryRow: View {
    let document: Document
    let past: PastEdit

    var body: some View {
        let isNow = past.edit == document.history.last
        let isHere = document.looking.map { $0 == past.edit } ?? isNow
        Button {
            document.look(at: past.edit)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(past.label).strikethrough(past.isUndone).lineLimit(2)
                    .foregroundStyle(past.isUndone ? .secondary : .primary)
                if let summary = document.summary(of: past.edit) {
                    Text(summary).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                }
                Text(
                    "\(past.isUndone ? "Undone · " : "")\(past.edit.at.date.formatted(date: .omitted, time: .shortened)) · \(document.name(of: past.edit.by))"
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 6).fill(isHere ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
        )
        .accessibilityAddTraits(isHere ? .isSelected : [])
        .contextMenu {
            Button("Go Back to This") { document.goBack(to: past.edit, onlyTrack: false) }.disabled(isNow)
            Button("Go Back for This Track Only") { document.goBack(to: past.edit, onlyTrack: true) }
                .disabled(isNow || document.track == nil)
            Button(past.isOff ? "Redo" : "Undo") { document.undo(past) }
        }
    }
}

/// What the one being looked at did.
private struct HistoryDetails: View {
    let document: Document
    let past: PastEdit

    var body: some View {
        let edit = past.edit
        let lines = document.details(of: edit).lines
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.prefix(50).enumerated()), id: \.offset) { Text($0.element) }
                    if lines.count > 50 { Text("and \(lines.count - 50) more").foregroundStyle(.secondary) }
                    if lines.isEmpty { Text("Nothing to show").foregroundStyle(.secondary) }
                }
                .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 130).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(past.isOff ? "Redo" : "Undo") { document.undo(past) }.help("Leaves what's been done since")
                Button("Go Back for This Track Only") { document.goBack(to: edit, onlyTrack: true) }
                    .disabled(document.track == nil)
            }
            .controlSize(.small)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Above the timeline, while the project's as it was.
struct PastBar: View {
    let document: Document
    let edit: Edit

    var body: some View {
        HStack {
            Label(
                "As it was on \(edit.at.date.formatted(date: .abbreviated, time: .shortened)), after \"\(edit.label)\"",
                systemImage: "clock.arrow.circlepath"
            )
            .lineLimit(1)
            Spacer()
            Button("Go Back to This") { document.goBack(to: edit, onlyTrack: false) }
                .help("What's been done since stays in the history")
            Button("Return to Now") { document.look(at: nil) }.keyboardShortcut(.cancelAction)
        }
        .padding(8).background(.tint.opacity(0.18))
    }
}
