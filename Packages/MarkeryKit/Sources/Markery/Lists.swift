import MarkeryModel
import SwiftUI

/// The lists tracks are in, and the changes to them.
extension Document {
    /// The one the chosen track is in, or the first, for what's added next.
    var currentList: Item? {
        let list = selection.flatMap { project[$0] }?[.list].flatMap { project[$0] }
        return list.flatMap { $0.isRemoved ? nil : $0 } ?? lists.first
    }

    /// The lists a track is in.
    func lists(with track: Item) -> [Item] {
        let ids = Set(project.all(.item, of: .track, track.id).compactMap { $0[.list] })
        return lists.filter { ids.contains($0.id) }
    }

    /// Adds a track with nothing in it, to mark up before there's any audio, and
    /// answers its row.
    @discardableResult func addTrack(to list: Item? = nil) -> String? {
        let taken = Set(project.all(.track).compactMap { $0[.name]?.lowercased() })
        let free = (1...).lazy.map { "Track \($0)" }.first { !taken.contains($0.lowercased()) }!
        let track = Change(new: .track)
        let version = Change(new: .version).setting(.track, track.id).setting(.name, "1")
            .setting(.order, Order.between(nil, nil))
        var changes = [track.setting(.name, free).setting(.version, version.id), version]
        var row = track.id
        if let list = list ?? currentList {
            let last = project.all(.item, of: .list, list.id).compactMap { $0[.order] }.max()
            let place = Change(new: .item).setting(.list, list.id).setting(.track, track.id)
                .setting(.order, Order.between(last, nil))
            changes.append(place)
            row = place.id
        }
        edit("Add track", changes)
        guard project[track.id] != nil else { return nil }
        selection = row
        return row
    }

    /// Adds a list, with these tracks in it, and answers its id.
    @discardableResult func addList(_ name: String? = nil, with tracks: [Item] = []) -> String? {
        let taken = Set(lists.compactMap { $0[.name]?.lowercased() })
        let free = (1...).lazy.map { "List \($0)" }.first { !taken.contains($0.lowercased()) }!
        let list = Change(new: .list).setting(.name, name ?? free)
            .setting(.order, Order.between(lists.last?[.order], nil))
        edit("Add list", [list] + places(for: tracks, in: list.id, after: nil))
        return project[list.id] == nil ? nil : list.id
    }

    private func places(for tracks: [Item], in list: String, after last: String?) -> [Change] {
        var last = last
        return tracks.map { track in
            last = Order.between(last, nil)
            return Change(new: .item).setting(.list, list).setting(.track, track.id).setting(.order, last)
        }
    }

    /// Its tracks stay in the project, in their other lists or in none.
    func removeList(_ list: Item) {
        let places = project.all(.item, of: .list, list.id)
        let track = track
        edit("Remove \(list[.name] ?? "list")", [.remove(list.id)] + places.map { .remove($0.id) })
        if let track, self.track == nil { choose(track: track) }
    }

    /// Up or down among the lists.
    func moveList(_ list: Item, by places: Int) {
        let lists = lists
        guard let from = lists.firstIndex(where: { $0.id == list.id }), lists.indices.contains(from + places) else {
            return
        }
        let to = from + places
        let order = { (place: Int) in lists.indices.contains(place) ? lists[place][.order] : nil }
        let new = places < 0 ? Order.between(order(to - 1), order(to)) : Order.between(order(to), order(to + 1))
        edit("Move \(list[.name] ?? "list")", [Change(list.id).setting(.order, new)])
    }

    /// At the end of a list, if it isn't in it already.
    func add(_ track: Item, to list: Item) {
        guard !lists(with: track).contains(where: { $0.id == list.id }) else { return }
        let last = project.all(.item, of: .list, list.id).compactMap { $0[.order] }.max()
        edit(
            "Add \(track[.name] ?? "track") to \(list[.name] ?? "list")", places(for: [track], in: list.id, after: last)
        )
        // it was chosen under Not in a List, which it's left
        if selection == track.id { choose(row: track) }
    }

    /// Takes a track out of one list. It stays in the project.
    func removeFromList(_ row: Row) {
        guard let place = project[row.id], place.kind == .item, let list = place[.list].flatMap({ project[$0] }) else {
            return
        }
        let isChosen = selection == row.id
        edit("Remove \(row.track[.name] ?? "track") from \(list[.name] ?? "list")", [.remove(row.id)])
        if isChosen { choose(row: row.track) }
    }

    /// The next track in the list that's on screen, or the one before.
    func goToTrack(_ direction: Int) {
        let rows = rowsAround
        guard let now = rows.firstIndex(where: { $0.id == selection }), rows.indices.contains(now + direction) else {
            return
        }
        selection = rows[now + direction].id
    }

    /// The list the track on screen was chosen in, or the tracks in none.
    var rowsAround: [Row] {
        lists.lazy.map { self.rows(in: $0) }.first { rows in rows.contains { $0.id == self.selection } } ?? loose
    }

    /// Another place the same track is, so it stays on screen.
    private func choose(row track: Item) {
        let rows: [Row] = lists.flatMap { self.rows(in: $0) } + loose
        selection = rows.first { $0.track.id == track.id }?.id
    }

    /// The track's own, so with no stem chosen.
    func showDetails(of row: Row) {
        selection = row.id
        chosenStems = []
        layout.show(.stem)
    }

    /// What Delete does to a row: takes it out of the list if it's in others
    /// too, and out of the project if not.
    func delete(_ row: Row) {
        let isElsewhere = project.all(.item, of: .track, row.track.id).count > 1
        if isElsewhere, project[row.id]?.kind == .item { removeFromList(row) } else { remove(row.track) }
    }
}

struct TrackList: View {
    @Bindable var document: Document
    /// A row's id, or a list's.
    @State private var renaming: String?

    var body: some View {
        List(selection: $document.selection) {
            ForEach(document.lists) { list in
                Section {
                    let rows = document.rows(in: list)
                    ForEach(rows) { row($0, in: list) }
                        .onMove { document.move($0, to: $1, in: list) }
                    if rows.isEmpty { Text("No tracks").foregroundStyle(.tertiary).selectionDisabled() }
                } header: {
                    header(list)
                }
            }
            if !document.loose.isEmpty {
                Section(document.lists.isEmpty ? "Tracks" : "Not in a List") {
                    ForEach(document.loose) { row($0, in: nil) }
                }
            }
        }
        // plain, as what's behind the window tints a sidebar's own background
        .listStyle(.sidebar).scrollContentBackground(.hidden)
        .onDeleteCommand {
            let rows: [Document.Row] = document.lists.flatMap { document.rows(in: $0) } + document.loose
            if let row = rows.first(where: { $0.id == document.selection }) { document.delete(row) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            document.offer(urls)
            return true
        }
        // Double-clicking a track renames it. A row's own menu comes before this.
        .contextMenu(forSelectionType: String.self) { _ in
            Button("New Track") { addTrack() }.disabled(!document.canEdit)
            Button("New List", action: addList).disabled(!document.canEdit)
        } primaryAction: {
            if document.canEdit { renaming = $0.first }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button("New Track", systemImage: "plus") { addTrack() }
                Spacer()
                Button("New List", systemImage: "plus", action: addList)
            }
            .buttonStyle(.borderless).controlSize(.small).disabled(!document.canEdit)
            .padding(8).background(.bar)
        }
    }

    private func addTrack(to list: Item? = nil) { renaming = document.addTrack(to: list) }
    private func addList() { renaming = document.addList() }

    private func editing(_ id: String) -> Binding<Bool> {
        Binding(get: { renaming == id }, set: { renaming = $0 ? id : nil })
    }

    private func header(_ list: Item) -> some View {
        Name(text: list[.name] ?? "Untitled", isEditing: editing(list.id)) { document.rename(list, to: $0) }
            .contextMenu {
                Button("New Track") { addTrack(to: list) }
                Button("Rename") { renaming = list.id }
                Button("Move Up") { document.moveList(list, by: -1) }.disabled(document.lists.first?.id == list.id)
                Button("Move Down") { document.moveList(list, by: 1) }.disabled(document.lists.last?.id == list.id)
                Divider()
                Button("Remove List", role: .destructive) { document.removeList(list) }
                    .help("Its tracks stay in the project")
            }
            .disabled(!document.canEdit)
    }

    private func row(_ row: Document.Row, in list: Item?) -> some View {
        HStack(spacing: 5) {
            if row.track[.show] == true {
                Image(systemName: "film.stack").foregroundStyle(.secondary).accessibilityLabel("Show")
            }
            Name(text: row.track[.name] ?? "Untitled", isEditing: editing(row.id), takesClicks: false) {
                document.rename(row.track, to: $0)
            }
        }
        .tag(row.id)
        .contextMenu {
            Group {
                Button("Rename") { renaming = row.id }
                Button("Details") { document.showDetails(of: row) }
                Menu("Add to List") {
                    let has = Set(document.lists(with: row.track).map(\.id))
                    ForEach(document.lists) { list in
                        Button(list[.name] ?? "Untitled") { document.add(row.track, to: list) }
                            .disabled(has.contains(list.id))
                    }
                    Divider()
                    Button("New List") { renaming = document.addList(with: [row.track]) }
                }
                Toggle(
                    "Show Record",
                    isOn: Binding(get: { row.track[.show] == true }, set: { document.setShow($0, row.track) }))
                Divider()
                if let list {
                    Button("Remove from \(list[.name] ?? "List")") { document.removeFromList(row) }
                }
                Button("Remove from Project", role: .destructive) { document.remove(row.track) }
            }
            .disabled(!document.canEdit)
        }
    }
}
