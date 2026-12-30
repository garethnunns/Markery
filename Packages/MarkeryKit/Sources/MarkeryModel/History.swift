extension Project {
    /// The song something belongs to, or the song itself.
    public func song(of id: String) -> String? {
        guard let item = items[id] else { return nil }
        if item.kind == .song { return id }
        return item[.song] ?? item[.track].flatMap { items[$0]?[.song] }
    }

    /// What would make this project as it was, or only one of its songs.
    /// People and media are left alone: a file that's been copied in since is
    /// no worse for it.
    func changes(back past: Project, song: String? = nil) -> [Change] {
        var changes: [Change] = []
        for (id, now) in items where now.kind != .person && now.kind != .media {
            if let song, self.song(of: id) != song, past.song(of: id) != song { continue }
            guard let was = past.items[id] else {
                if !now.isRemoved { changes.append(.remove(id)) }
                continue
            }
            if was.isRemoved, now.isRemoved { continue }
            var fields: [String: Value] = [:]
            for (name, field) in now.fields where name != "kind" {
                let old = was.fields[name]?.value ?? .null
                if old != field.value { fields[name] = old }
            }
            if !fields.isEmpty { changes.append(Change(id, fields)) }
        }
        if let song {
            // its markers need the lanes they were in
            let lanes = Set(past.all(.marker, of: .song, song).compactMap { $0[.lane] })
            for lane in lanes where items[lane]?.isRemoved == true && past.items[lane]?.isRemoved == false {
                changes.append(Change(lane, ["removed": .null]))
            }
        }
        return changes.sorted { $0.id < $1.id }
    }
}

extension ProjectFile {
    /// The project as an edit left it, or as it was just before one.
    public func project(after edit: Edit) -> Project { project { $0.at <= edit.at } }
    public func project(before edit: Edit) -> Project { project { $0.at < edit.at } }

    private func project(_ isIn: (Edit) -> Bool) -> Project {
        var project = Project()
        for edit in edits where isIn(edit) { project.apply(edit) }
        return project
    }

    /// Makes the project as an edit left it, as a new edit, so what's been done
    /// since is still in the history. With a song, only that goes back.
    @discardableResult public func goBack(to edit: Edit, song: String? = nil) throws -> Edit? {
        try perform("Go back to \"\(edit.label)\"", project.changes(back: project(after: edit), song: song))
    }

    /// Whether there's anything of it left to undo.
    public func canUndo(_ edit: Edit) -> Bool { canEdit && !changes(undoing: edit).isEmpty }

    /// Whether it undid something, rather than doing it or redoing it.
    func isUndo(_ edit: Edit) -> Bool {
        var (isUndo, last) = (false, edit)
        while let of = last.undoes, let earlier = edits.first(where: { $0.reference == of }), earlier.at < last.at {
            (isUndo, last) = (!isUndo, earlier)
        }
        return isUndo
    }

    func changes(undoing edit: Edit) -> [Change] {
        let before = project(before: edit)
        return edit.set.compactMap { change in
            guard let now = project[change.id], now.kind != .person, now.kind != .media else { return nil }
            guard let was = before[change.id] else { return now.isRemoved ? nil : .remove(change.id) }
            let fields = change.fields.filter { name, _ in name != "kind" && now.fields[name]?.at == edit.at }
                .reduce(into: [String: Value]()) { $0[$1.key] = was.fields[$1.key]?.value ?? .null }
                .filter { name, value in value != now.fields[name]?.value ?? .null }
            return fields.isEmpty ? nil : Change(change.id, fields)
        }
    }
}
