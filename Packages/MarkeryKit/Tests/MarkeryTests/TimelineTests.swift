import AppKit
import MarkeryEngine
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func zoomingHoldsWhatIsUnderTheFingers() {
    let view = Viewport()
    view.resize(1_000)
    view.length = 200
    #expect(!view.isZoomed && view.span == 200)
    view.zoom(4, at: 750)
    #expect(view.span == 50 && abs(view.seconds(750) - 150) < 1e-9)
    view.scroll(100)
    #expect(abs(view.start - 117.5) < 1e-9)
    view.scroll(1e6)
    #expect(view.start == 150)
    view.zoom(1e9, at: 0)
    #expect(abs(view.perPoint - 1.0 / 1_500) < 1e-12)
    view.zoom(1e-9, at: 500)
    #expect(!view.isZoomed && view.start == 0)

    // it keeps up with the playhead, unless somebody has looked elsewhere
    view.zoom(4, at: 0)
    view.follow(49.9)
    #expect(view.start == 0)
    view.follow(50.1)
    #expect(abs(view.start - 47.6) < 1e-9)
    view.scroll(to: 120)
    view.follow(50.2)
    #expect(view.start == 120)
    // but goes with it when it jumps
    view.follow(10)
    #expect(view.start == 7.5)
}

@Test func moments() {
    #expect(moment("1:02.5") == Ticks(seconds: 62.5))
    #expect(moment("1:00:00") == Ticks(seconds: 3_600))
    #expect(moment("7.25") == Ticks(seconds: 7.25))
    #expect(["", "x", "1:", "-3", "1:2:3:4", "nan"].map { moment($0) } == [nil, nil, nil, nil, nil, nil])
    #expect(text(Ticks(seconds: 62.5)) == "1:02.500")
}

/// A document with a song in it, half a second long.
@MainActor private func withSong(_ body: @MainActor (Document) async throws -> Void) async throws {
    _ = NSApplication.shared
    try await withDocument { document, songs in
        document.offer([songs.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        try await body(document)
    }
}

@MainActor @Test func lanesAndMarkers() async throws {
    try await withSong { document in
        // the first makes a lane for itself, all in one step
        document.addMarker(at: 0.1)
        #expect(document.lanes.map(\.name) == ["Cues"] && document.markers.count == 1)
        document.undo()
        #expect(document.lanes.isEmpty && document.markers.isEmpty)
        document.redo()
        document.addMarker(at: 0.1)
        #expect(document.markers.count == 1, "one on top of another can't be seen")

        document.addLane(following: StemType.all.first { $0.id == "kick" })
        document.addLane()
        #expect(document.lanes.map(\.name) == ["Cues", "Kick", "Lane 3"])
        #expect(document.lanes[1].colour == Colours.stem("kick"))
        document.move(document.lanes[2], by: -1)
        #expect(document.lanes.map(\.name) == ["Cues", "Lane 3", "Kick"])
        document.move(document.lanes[0], by: 1)
        #expect(document.lanes.map(\.name) == ["Lane 3", "Cues", "Kick"])

        document.addMarker(at: 0.3, in: document.lanes[2].id)
        document.chooseAllMarkers()
        // none goes before the start, and they keep their spacing
        document.moveMarkers(by: Ticks(seconds: -1))
        #expect(document.markers.map { ($0.time.seconds * 1_000).rounded() } == [0, 200])
        document.nudgeMarkers(frames: 1)
        #expect(document.markers[0].time == Ticks(TimecodeRate.fps25.ticksPerFrame))
        document.undo()
        #expect(document.markers[0].time == Ticks(0) && document.undoLabel == "Move 2 markers")

        // a lane takes its markers with it, and brings them back
        document.remove(document.lanes[2].item)
        #expect(document.markers.count == 1)
        document.undo()
        #expect(document.markers.count == 2)
        document.chooseAllMarkers()
        document.removeMarkers()
        #expect(document.markers.isEmpty && document.chosenMarkers.isEmpty)
        #expect(document.undoLabel == "Delete 2 markers")
    }
}

@MainActor @Test func waveformsStayInTheProject() async throws {
    try await withSong { document in
        for stem in document.stems { await document.readPeaks(of: stem) }
        #expect(document.peaks.count == 2)
        let saved = try FileManager.default.contentsOfDirectory(atPath: document.url.appending(path: "waveforms").path)
        #expect(!saved.isEmpty && saved.allSatisfy { $0.hasSuffix(".peaks") })
        #expect(document.problems.isEmpty)
    }
}

@MainActor @Test func theMouseWorksOnMarkers() async throws {
    try await withSong { document in
        document.addLane()
        document.addLane()
        document.view.resize(500)
        let lanes = LanesView(document)
        lanes.frame = NSRect(x: 0, y: 0, width: 500, height: 60)
        let window = NSWindow(contentRect: lanes.frame, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = lanes
        func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double, _ flags: NSEvent.ModifierFlags = []) -> NSEvent
        {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: 60 - y), modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        @MainActor func drag(_ from: (Double, Double), _ to: (Double, Double), _ flags: NSEvent.ModifierFlags = []) {
            lanes.mouseDown(with: mouse(.leftMouseDown, from.0, from.1, flags))
            lanes.mouseDragged(with: mouse(.leftMouseDragged, (from.0 + to.0) / 2, (from.1 + to.1) / 2, flags))
            lanes.mouseDragged(with: mouse(.leftMouseDragged, to.0, to.1, flags))
            lanes.mouseUp(with: mouse(.leftMouseUp, to.0, to.1, flags))
        }
        // half a second over 500 points: a point is a thousandth
        for time in [0.1, 0.2, 0.4] { document.addMarker(at: time, in: document.lanes[0].id) }
        @MainActor func times() -> [Double] { document.markers.map { ($0.time.seconds * 1_000).rounded() } }

        drag((102, 15), (152, 45))
        #expect(times() == [150, 200, 400])
        #expect(document.markers[0].lane == document.lanes[1].id)
        // near another it goes to it exactly
        drag((400, 15), (204, 15))
        #expect(document.markers[1].time == document.markers[2].time)
        document.undo()
        // across nothing, it chooses what's inside
        drag((250, 2), (120, 58))
        #expect(document.chosenMarkers.count == 2)
        drag((200, 15), (230, 15))
        #expect(times() == [180, 230, 400])
        // a click that slips isn't a move
        drag((400, 15), (402, 15))
        #expect(times() == [180, 230, 400] && document.chosenMarkers.count == 1)
        drag((300, 15), (300, 15))
        #expect(document.chosenMarkers.isEmpty)

        // two fingers across scroll it, once it's zoomed
        document.view.zoom(1.25, at: 0)
        @MainActor func scroll(_ across: Int32, _ down: Int32, _ flags: CGEventFlags = []) throws {
            let event = try #require(
                CGEvent(
                    scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down, wheel2: across, wheel3: 0)
            )
            event.flags = flags
            lanes.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
        try scroll(-50, 3)
        #expect(abs(document.view.start - 0.04) < 1e-6)
        try scroll(2, -100)
        #expect(abs(document.view.start - 0.04) < 1e-6)
        let before = document.view.perPoint
        try scroll(0, 20, .maskCommand)
        #expect(document.view.perPoint < before)
    }
}

@MainActor @Test func twoThousandMarkersDrawQuickly() async throws {
    try await withSong { document in
        var changes: [Change] = []
        for lane in 0..<8 {
            document.addLane()
            for place in 0..<250 {
                changes.append(
                    Change(new: .marker).setting(.song, document.song!.id).setting(.lane, document.lanes[lane].id)
                        .setting(.name, "Cue \(place)").setting(.time, Ticks(seconds: Double(place) * 0.002)))
            }
        }
        document.edit("Add 2000 markers", changes)
        document.view.resize(1_400)
        let lanes = LanesView(document)
        lanes.frame = NSRect(x: 0, y: 0, width: 1_400, height: 240)
        let picture = try #require(lanes.bitmapImageRepForCachingDisplay(in: lanes.bounds))
        lanes.cacheDisplay(in: lanes.bounds, to: picture)
        for chosen in [Set<String>(), Set(document.markers.map(\.id))] {
            document.chosenMarkers = chosen
            let took = ContinuousClock().measure {
                for _ in 0..<10 { lanes.cacheDisplay(in: lanes.bounds, to: picture) }
            }
            print("2,000 markers, \(chosen.count) chosen, drawn in \(took / 10)")
            #expect(took / 10 < .milliseconds(100))
        }
    }
}
