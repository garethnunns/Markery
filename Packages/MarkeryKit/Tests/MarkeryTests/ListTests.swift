import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func aSongCanBeInSeveralLists() async throws {
    try await withDocument { document, songs in
        document.offer([songs])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        @MainActor func names(_ place: Int) -> [String] {
            document.rows(in: document.lists[place]).compactMap { $0.song[.name] }
        }
        #expect(names(0) == ["One", "Three", "Two"])
        let two = try #require(document.rows(in: document.lists[0]).last)

        document.addList("B List", with: [two.song])
        #expect(names(1) == ["Two"] && document.undoLabel == "Add list")
        document.add(two.song, to: document.lists[1])
        #expect(names(1) == ["Two"], "it's in it already")
        #expect(document.lists(with: two.song).count == 2)
        document.moveList(document.lists[1], by: -1)
        #expect(document.lists.map { $0[.name] } == ["B List", "Set List"])
        document.moveList(document.lists[0], by: -1)
        #expect(document.lists.map { $0[.name] } == ["B List", "Set List"], "there's nowhere above it")

        // out of one list it's still in the other, and on screen
        document.selection = two.id
        #expect(document.currentList?[.name] == "Set List")
        document.delete(two)
        #expect(names(1) == ["One", "Three"] && document.song?.id == two.song.id && document.loose.isEmpty)
        // it's in no other now, so this takes it out of the project
        let last = try #require(document.rows(in: document.lists[0]).first)
        document.delete(last)
        #expect(document.project.all(.song).count == 2)
        document.undo()
        #expect(names(0) == ["Two"])

        // a list's songs aren't removed with it
        document.selection = document.rows(in: document.lists[0]).first?.id
        document.removeList(document.lists[0])
        #expect(document.loose.map(\.song.id) == [two.song.id] && document.song?.id == two.song.id)
        document.add(two.song, to: document.lists[0])
        #expect(document.loose.isEmpty && names(0) == ["One", "Three", "Two"] && document.song?.id == two.song.id)
        #expect(document.addList() != nil && document.lists.last?[.name] == "List 1")
    }
}
