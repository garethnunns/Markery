import Foundation

/// When an edit was made, and by which writer. Edits are put in this order, so
/// all computers agree on which came last.
public struct Stamp: Hashable, Comparable, Sendable {
    public var milliseconds: Int64
    /// For edits in the same millisecond.
    public var counter: Int64
    public var writer: String

    public static func < (a: Stamp, b: Stamp) -> Bool {
        (a.milliseconds, a.counter, a.writer) < (b.milliseconds, b.counter, b.writer)
    }

    public var date: Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }
}

/// New values for some of one thing's fields.
public struct Change: Hashable, Sendable {
    public var id: String
    public var fields: [String: Value]

    public init(_ id: String, _ fields: [String: Value] = [:]) {
        self.id = id
        self.fields = fields
    }

    /// Something new, of this kind.
    public init(new kind: Kind, id: String = UUID().uuidString.lowercased()) {
        self.init(id, ["kind": .string(kind.rawValue)])
    }

    public static func remove(_ id: String) -> Change { Change(id, ["removed": .bool(true)]) }

    /// Nil clears a field.
    public func setting<T: FieldValue>(_ field: Field<T>, _ value: T?) -> Change {
        var change = self
        change.fields[field.name] = value?.field ?? .null
        return change
    }
}

/// One undo step: a line of a writer's history.
public struct Edit: Hashable, Sendable {
    /// Finds an edit: its writer, and its place in what they've written.
    public struct Reference: Hashable, Sendable {
        public var writer: String
        public var n: Int
    }

    public var n: Int
    public var at: Stamp
    /// The id of the person who made it.
    public var by: String
    public var label: String
    public var undoes: Reference?
    public var set: [Change]

    public var reference: Reference { Reference(writer: at.writer, n: n) }
}

extension Edit {
    /// Nil if it isn't an edit.
    init?(line: Data, writer: String) {
        guard case .object(let object) = Value(line: line),
            let n = object["n"].flatMap(Int.init(field:)), n > 0,
            case .array(let at) = object["at"], at.count == 2, case .int(let milliseconds) = at[0],
            case .int(let counter) = at[1], case .array(let set) = object["set"]
        else { return nil }
        self.n = n
        self.at = Stamp(milliseconds: milliseconds, counter: counter, writer: writer)
        by = object["by"].flatMap(String.init(field:)) ?? ""
        label = object["label"].flatMap(String.init(field:)) ?? ""
        if case .object(let undone) = object["undoes"], let of = undone["writer"].flatMap(String.init(field:)),
            let n = undone["n"].flatMap(Int.init(field:))
        {
            undoes = Reference(writer: of, n: n)
        }
        self.set = []
        for change in set {
            guard case .object(var fields) = change, case .string(let id) = fields.removeValue(forKey: "id") else {
                return nil
            }
            self.set.append(Change(id, fields))
        }
    }

    func line() throws -> Data {
        var object: [String: Value] = [
            "n": n.field, "at": .array([.int(at.milliseconds), .int(at.counter)]), "by": by.field,
            "label": label.field,
            "set": .array(set.map { .object($0.fields.merging(["id": $0.id.field]) { _, id in id }) }),
        ]
        if let undoes { object["undoes"] = .object(["writer": undoes.writer.field, "n": undoes.n.field]) }
        return try Value.object(object).line() + Data([UInt8(ascii: "\n")])
    }
}
