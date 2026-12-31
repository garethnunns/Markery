import AppKit
import MarkeryModel
import SwiftUI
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

/// By the table's own double-click, as a made-up one from the mouse goes nowhere.
@MainActor @Test func aTrackIsRenamedByDoubleClickingIt() async throws {
    try await withSong { document in
        let host = NSHostingView(rootView: SongList(document: document))
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 260, height: 400), styleMask: [], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(20)) }
        @MainActor func parts(of view: NSView) -> [NSView] { [view] + view.subviews.flatMap(parts(of:)) }
        let table = try #require(parts(of: host).compactMap { $0 as? NSTableView }.first)
        let row = table.numberOfRows - 1
        let clicked: @convention(block) (AnyObject) -> Int = { _ in row }
        class_replaceMethod(
            type(of: table), #selector(getter: NSTableView.clickedRow), imp_implementationWithBlock(clicked), "q@:")
        table.selectRowIndexes([row], byExtendingSelection: false)
        window.makeFirstResponder(table)
        table.sendAction(table.doubleAction, to: table.target)
        for _ in 0..<100 where !(window.firstResponder is NSTextView) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let editor = try #require(window.firstResponder as? NSTextView, "what's typed goes to its name")
        #expect(editor.string == document.song?[.name])
        editor.selectAll(nil)
        editor.insertText("Renamed", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        for _ in 0..<50 where document.song?[.name] != "Renamed" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(document.song?[.name] == "Renamed")
    }
}
