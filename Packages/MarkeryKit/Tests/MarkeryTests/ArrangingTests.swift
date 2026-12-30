import AppKit
import MarkeryModel
import SwiftUI
import Testing

@testable import Markery

@MainActor @Test func lanesGoWhereTheyAreDragged() async throws {
    try await withSong { document in
        document.foldsDrums = false
        let kick = try #require(document.stems.first { $0.type?.id == "kick" })
        let kickType = try #require(document.stemTypes.first { $0.id == "kick" })
        document.addLane()
        document.addLane()
        document.addLane(following: kickType)
        let (first, second, linked) = (document.lanes[0], document.lanes[1], document.lanes[2])
        let names = { (place: Markery.Document.LanePlace) in document.lanes(at: place).map(\.id) }
        #expect(names(.top) == [first.id, second.id])
        #expect(names(.stem(kick.id)) == [linked.id])

        // one with no link can go under a stem, before the lane that's there
        document.put(.lane(second.id), .lane(.stem(kick.id), before: linked.id))
        #expect(names(.top) == [first.id])
        #expect(names(.stem(kick.id)) == [second.id, linked.id])
        #expect(document.lanes.first { $0.id == second.id }?.item[.stemType] == nil)
        // and one with a link can leave its stem, and go back
        document.put(.lane(linked.id), .lane(.top, before: first.id))
        #expect(names(.top) == [linked.id, first.id])
        document.put(.lane(linked.id), .lane(.stem(kick.id), before: nil))
        #expect(names(.stem(kick.id)) == [second.id, linked.id])
        #expect(document.project[linked.id]?[.below] == nil)
        // where it is already isn't a change
        let label = document.undoLabel
        document.put(.lane(linked.id), .lane(.stem(kick.id), before: nil))
        #expect(document.undoLabel == label)
        document.undo()
        #expect(names(.top) == [linked.id, first.id])
    }
}

@MainActor @Test func stemsGoWhereTheyAreDragged() async throws {
    try await withSong { document in
        document.foldsDrums = false
        let shown = { document.stemRows.flatMap { $0.stems.map(\.id) } }
        let before = shown()
        let rows = document.stemRows
        for group in rows {
            guard case .stem(let stem) = group else { continue }
            document.put(.stem(stem.id), .row(before: nil))
            #expect(shown().last == stem.id)
            #expect(Set(shown()) == Set(before))
            if shown() != before { document.undo() }
            #expect(shown() == before)
        }
        if let kit = rows.first(where: { $0.id == "drums" })?.stems, let last = kit.last {
            document.put(.stem(last.id), .drum(before: kit[0].id))
            #expect(document.stemRows.first { $0.id == "drums" }?.stems.first?.id == last.id)
            document.undo()
            document.put(.drums, .row(before: nil))
            #expect(document.stemRows.last?.id == "drums")
        }
    }
}

/// On the rows as they're laid out.
@MainActor @Test func theLineIsWhereItLands() async throws {
    try await withSong { document in
        document.foldsDrums = false
        for _ in 0..<3 { document.addLane() }
        let host = NSHostingView(rootView: SongView(document: document, song: document.song!))
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 900, height: 700), styleMask: [], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(20)) }
        let arranger = document.arranger
        let ids = document.lanes.map(\.id)
        let last = try #require(arranger.places[.lane(ids[2])])
        arranger.drag(.lane(ids[0]), to: last.upperBound - 2, in: document)
        #expect(arranger.landing?.y == last.upperBound)
        arranger.drop(in: document)
        #expect(document.lanes(at: .top).map(\.id) == [ids[1], ids[2], ids[0]])
        #expect(arranger.moving == nil && arranger.landing == nil)

        // under the kick, which has no lanes yet
        let kick = try #require(document.stems.first { $0.type?.id == "kick" })
        let under = try #require(arranger.places[.stem(kick.id)]).upperBound
        arranger.drag(.lane(ids[1]), to: under + 3, in: document)
        #expect(arranger.landing?.target == .lane(.stem(kick.id), before: nil))
        arranger.drop(in: document)
        #expect(document.lanes(at: .stem(kick.id)).map(\.id) == [ids[1]])
        window.contentView = nil
    }
}

@MainActor @Test func theListAndSectionsFollow() async throws {
    try await withSong { document in
        for time in 0..<40 { document.addMarker(at: Double(time) * 0.01) }
        document.addSection(at: 0)
        document.addSection(at: 0.2)
        document.showPlace(0.1)
        #expect(document.sectionHere == document.sections[0].id)
        document.showPlace(0.2)
        #expect(document.sectionHere == document.sections[1].id)

        let list = MarkerTableKeeper(document)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = list.scroll
        list.show(document.markerRows(markers: true, sections: false, matching: ""), chosen: [], hasGrid: false)
        window.contentView?.layoutSubtreeIfNeeded()
        list.follow(to: 0.305)
        #expect(list.here == document.markers[30].id)
        for _ in 0..<30 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(list.table.rows(in: list.table.visibleRect).contains(30))
        list.follow(to: 0)
        #expect(list.here == document.markers[0].id)
    }
}
