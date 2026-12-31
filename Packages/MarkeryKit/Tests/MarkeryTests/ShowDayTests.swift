import AppKit
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func nothingChangesInShowMode() async throws {
    try await withSong { document in
        document.addMarker(at: 0.1)
        #expect(document.canLock)
        document.lock(true)
        defer { document.lock(false) }
        let before = document.history.count
        document.addMarker(at: 0.2)
        document.addSection(at: 0)
        document.undo()
        document.addTrack()
        #expect(document.history.count == before && document.markers.count == 1 && document.error == nil)
        #expect(!document.canEdit && document.undoLabel == nil)

        // it still plays and moves around
        try await wait { document.transport.isLoading }
        document.transport.seek(to: 0.3)
        #expect(document.transport.position == 0.3)

        // and is still on if it's opened again
        let again = Document(
            try ProjectFile(opening: document.url, person: "me", memory: document.url.appending(path: "../memory2")))
        #expect(again.isLocked)
        again.close()

        document.lock(false)
        document.undo()
        #expect(document.markers.isEmpty)
    }
}

@MainActor @Test func theShowViewCountsDown() async throws {
    try await withSong { document in
        document.addSection(at: 0)
        document.addMarker(at: 0.25)
        document.addMarker(at: 0.4)
        document.addStack()
        let lanes = LiveLanes(
            "test", hasHits: false, defaults: try #require(UserDefaults(suiteName: "live-\(UUID())")))
        var now = Upcoming(in: document, at: 0, lanes: lanes)
        #expect(now.section?.label == document.sections[0].label && now.cues.map(\.seconds) == [0.25, 0.4])
        // one at the playhead has been
        now = Upcoming(in: document, at: 0.25, lanes: lanes)
        #expect(now.cues.map(\.seconds) == [0.4] && now.gone > 0)
        #expect(document.lanes.map(lanes.has) == [true, false])
    }
    #expect(
        [65, 60, 59.2, 9.96, 9.9, 0.04, -1].map(Upcoming.countdown) == [
            "1:05", "1:00", "1:00", "10", "9.9", "0.0", "0.0",
        ])
}

@MainActor @Test func theWaterfallFallsToTheLine() async throws {
    try await withSong { document in
        document.addMarker(at: 0.4)
        let view = WaterfallView(document)
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 500)
        #expect(view.columns.count == 1)
        #expect(view.y(0.4, at: 0) < view.y(0.4, at: 0.2) && view.y(0.4, at: 0.4) == view.line)
        let was = view.ahead
        defer { view.zoom(was / view.ahead) }
        view.zoom(1000)
        #expect(view.ahead == WaterfallView.ahead.upperBound)
    }
}
