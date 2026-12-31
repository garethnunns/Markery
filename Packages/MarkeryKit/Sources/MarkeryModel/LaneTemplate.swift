import Foundation

/// A project's lanes, to start another with: their names, colours, fades,
/// stems and cues, in order, without any markers.
public struct LaneTemplate: Equatable, Sendable {
    public var name: String
    /// The stem types they go with, then the lanes.
    private var items: [Change]

    public init(_ name: String, from project: Project) {
        let lanes = project.all(.lane).sorted(by: .order)
        let used = Set(lanes.flatMap { [$0[.stemType], $0[.below]] }.compactMap { $0 })
        let types = project.all(.stemType).filter { used.contains($0.id) }.sorted(by: .order)
        self.name = name
        items = (types + lanes).map { Change($0.id, $0.fields.mapValues(\.value).filter { $0.key != "removed" }) }
    }

    public var lanes: [String] {
        items.filter { $0.kind == .lane }.map { change in change.fields["name"].flatMap { String(field: $0) } ?? "" }
    }

    /// What adds them to a project, after its own. One it has already, by id or
    /// by name, stays as it is there.
    public func changes(in project: Project) -> [Change] {
        var ids: [String: String] = [:]
        var changes: [Change] = []
        var last = project.all(.lane).compactMap { $0[.order] }.max()
        for item in items {
            guard let kind = item.kind else { continue }
            let name = item.fields["name"].flatMap { String(field: $0) } ?? ""
            let own =
                project[item.id].flatMap { $0.kind == kind && !$0.isRemoved ? $0 : nil }
                ?? project.all(kind).sorted(by: .order).first {
                    ($0[.name] ?? "").localizedCaseInsensitiveCompare(name) == .orderedSame
                }
            ids[item.id] = own?.id ?? item.id
            guard own == nil else { continue }
            var change = item
            for field in ["stemType", "below"] {
                guard let id = change.fields[field].flatMap({ String(field: $0) }), let here = ids[id] else { continue }
                change.fields[field] = .string(here)
            }
            // it can have been here once
            change.fields["removed"] = .null
            if kind == .lane {
                last = Order.between(last, nil)
                change = change.setting(.order, last)
            }
            changes.append(change)
        }
        return changes
    }

    // MARK: Keeping them

    public init?(_ value: Value) {
        guard case .object(let object) = value, case .string(let name)? = object["name"],
            case .array(let items)? = object["items"]
        else { return nil }
        self.name = name
        self.items = items.compactMap { item in
            guard case .object(var fields) = item, case .string(let id)? = fields.removeValue(forKey: "id") else {
                return nil
            }
            return Change(id, fields)
        }
    }

    public var value: Value {
        [
            "name": .string(name),
            "items": .array(items.map { .object($0.fields.merging(["id": .string($0.id)]) { $1 }) }),
        ]
    }
}

extension Change {
    fileprivate var kind: Kind? { fields["kind"].flatMap { String(field: $0) }.flatMap(Kind.init) }
}
