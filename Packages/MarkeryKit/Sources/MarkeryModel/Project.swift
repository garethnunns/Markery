import Foundation

/// The kinds of thing a project holds. docs/format.md has what each is.
public enum Kind: String, Sendable {
    case project, person, list, item, track, version, stem, clip, media, stemType, lane, marker, section, tempo, note,
        lyric, pattern, point
}

/// The name of a field, and what it holds.
public struct Field<T: FieldValue>: Sendable, Equatable {
    let name: String
    init(_ name: String) { self.name = name }
}

extension Field where T == String {
    public static var name: Self { .init("name") }
    public static var artist: Self { .init("artist") }
    /// A `Key`'s code.
    public static var key: Self { .init("key") }
    public static var order: Self { .init("order") }
    public static var colour: Self { .init("colour") }
    public static var icon: Self { .init("icon") }
    public static var text: Self { .init("text") }
    public static var note: Self { .init("note") }
    public static var number: Self { .init("number") }
    public static var startTimecode: Self { .init("startTimecode") }
    public static var output: Self { .init("output") }
    /// A `CueMessage`, as it's written.
    public static var sends: Self { .init("sends") }
    public static var sha256: Self { .init("sha256") }
    /// Where a copy is, in the project's `media`.
    public static var file: Self { .init("file") }
    public static var fileExtension: Self { .init("extension") }
    public static var path: Self { .init("path") }
    public static var sample: Self { .init("sample") }
    // ids of other things
    public static var list: Self { .init("list") }
    public static var track: Self { .init("track") }
    public static var version: Self { .init("version") }
    public static var stem: Self { .init("stem") }
    public static var media: Self { .init("media") }
    public static var stemType: Self { .init("stemType") }
    public static var lane: Self { .init("lane") }
    /// The one that a pattern plays again.
    public static var pattern: Self { .init("pattern") }
    /// What it is in the program it was imported from, `cuepilot:<id>`, so that
    /// importing it again changes it instead of adding another.
    public static var source: Self { .init("source") }
    /// Where a lane has been put, rather than with its stem.
    public static var below: Self { .init("below") }
}

extension Field where T == Ticks {
    public static var time: Self { .init("time") }
    public static var length: Self { .init("length") }
    public static var mediaStart: Self { .init("mediaStart") }
    /// Where a pattern stops.
    public static var end: Self { .init("end") }
}

extension Field where T == FadeLength {
    public static var fadeIn: Self { .init("fadeIn") }
    public static var fadeOut: Self { .init("fadeOut") }
}

extension Field where T == CurveHandle {
    public static var handleIn: Self { .init("handleIn") }
    public static var handleOut: Self { .init("handleOut") }
}

extension Field where T == [Ticks] {
    /// When each word of a line starts, after the line does.
    public static var words: Self { .init("words") }
}

extension Field where T == Int {
    public static var sampleRate: Self { .init("sampleRate") }
    public static var channels: Self { .init("channels") }
    public static var size: Self { .init("size") }
    public static var beats: Self { .init("beats") }
    public static var unit: Self { .init("unit") }
}

extension Field where T == Double {
    public static var gain: Self { .init("gain") }
    /// How much louder a clip is than its file, before its stem's level.
    public static var trim: Self { .init("trim") }
    public static var bpm: Self { .init("bpm") }
    /// How far up a curve is at a point, from 0 to 1.
    public static var value: Self { .init("value") }
}

extension Field where T == Bool {
    public static var muted: Self { .init("muted") }
    public static var solo: Self { .init("solo") }
    public static var ramp: Self { .init("ramp") }
    public static var linear: Self { .init("linear") }
    public static var done: Self { .init("done") }
    public static var ordersDrums: Self { .init("ordersDrums") }
    public static var removed: Self { .init("removed") }
}

extension Field where T == LaneHolds {
    /// What a lane has in it, if not markers.
    public static var holds: Self { .init("holds") }
}

/// What a lane can have in it instead of markers.
public enum LaneHolds: String, Sendable, FieldValue {
    /// Hits that go on and off: a cue stack.
    case hits
    /// Points that a curve goes through.
    case curve

    public init?(field: Value) { self.init(rawValue: String(field: field) ?? "") }
    public var field: Value { .string(rawValue) }
}

extension Field where T == TimecodeRate {
    public static var frameRate: Self { .init("frameRate") }
}

/// One thing in a project: a track, a marker. Each field remembers which edit
/// set it, so that edits can arrive in any order.
public struct Item: Identifiable, Sendable {
    public let id: String
    var fields: [String: (value: Value, at: Stamp)] = [:]

    public subscript<T: FieldValue>(_ field: Field<T>) -> T? { fields[field.name].flatMap { T(field: $0.value) } }

    /// Nil for one a newer Markery added, or whose first edit hasn't arrived.
    public var kind: Kind? { fields["kind"].flatMap { String(field: $0.value) }.flatMap(Kind.init) }

    /// When it was added.
    public var added: Date? { fields["kind"]?.at.date }

    public var isRemoved: Bool { self[.removed] == true }
}

/// Everything in a project, as its edits leave it.
public struct Project: Sendable {
    private(set) var items: [String: Item] = [:]

    public init() {}

    /// Field by field, the last edit to set one wins. The order they're
    /// applied in makes no difference, nor does applying one twice.
    public mutating func apply(_ edit: Edit) {
        for change in edit.set {
            for (name, value) in change.fields {
                if let current = items[change.id]?.fields[name], current.at >= edit.at { continue }
                items[change.id, default: Item(id: change.id)].fields[name] = (value, edit.at)
            }
        }
    }

    /// As it would be with some changes made, which are in nobody's history.
    public func with(_ changes: [Change]) -> Project {
        var project = self
        let last = Stamp(milliseconds: .max, counter: 0, writer: "")
        project.apply(Edit(n: 1, at: last, by: "", label: "", undoes: nil, set: changes))
        return project
    }

    /// Something by its id, even if it has been removed.
    public subscript(_ id: String) -> Item? { items[id] }

    /// All of a kind that haven't been removed, in no order.
    public func all(_ kind: Kind) -> [Item] { items.values.filter { $0.kind == kind && !$0.isRemoved } }

    /// For each track, the project without what's in the others, which is much
    /// quicker to look through for many of them.
    func apart(_ tracks: Set<String>) -> [String: Project] {
        var shared = Project()
        var own: [String: [String: Item]] = [:]
        for (id, item) in items {
            if let track = item[.track] {
                if tracks.contains(track) { own[track, default: [:]][id] = item }
            } else {
                shared.items[id] = item
            }
        }
        return Dictionary(
            uniqueKeysWithValues: tracks.map { track in
                var project = shared
                project.items.merge(own[track] ?? [:]) { $1 }
                return (track, project)
            })
    }

    /// Those of a kind that belong to something: a track's markers.
    public func all(_ kind: Kind, of parent: Field<String>, _ id: String) -> [Item] {
        let id = Value.string(id)
        return items.values.filter { $0.fields[parent.name]?.value == id && $0.kind == kind && !$0.isRemoved }
    }
}

extension Sequence where Element == Item {
    /// In order of a field, those without it first. The same on all
    /// computers: things in the same place are in order of their ids.
    public func sorted<T: Comparable>(by field: Field<T>) -> [Item] {
        map { ($0[field], $0) }.sorted { a, b in
            switch (a.0, b.0) {
            case (let x?, let y?) where x != y: x < y
            case (nil, _?): true
            case (_?, nil): false
            default: a.1.id < b.1.id
            }
        }.map(\.1)
    }
}
