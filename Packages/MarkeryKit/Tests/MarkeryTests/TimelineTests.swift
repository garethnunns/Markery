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

    // the slider says how far in it is, and sets it
    #expect(view.depth == 0)
    view.zoom(toDepth: 0.5)
    #expect(abs(view.depth - 0.5) < 1e-9 && view.isZoomed)
    view.zoom(toDepth: 1)
    #expect(abs(view.perPoint - 1.0 / 1_500) < 1e-12)
    view.zoom(toDepth: 0)
    #expect(!view.isZoomed)

    // a jump out of sight is gone to, and one that isn't leaves it alone
    view.zoom(4, at: 0)
    view.reveal(49.9)
    #expect(view.start == 0)
    view.reveal(60)
    #expect(view.start == 57.5)
}

@MainActor @Test func theTimelineFollowsThePlayhead() {
    // somebody who has asked for less movement gets a page at a time
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return }
    let view = Viewport()
    view.resize(1_000)
    view.length = 200
    view.zoom(4, at: 0)
    @MainActor func play(from: Double, to: Double) {
        for now in stride(from: from, through: to, by: 1.0 / 60) { view.keepUp(with: now, after: 1.0 / 60) }
    }
    // it waits for the playhead to get to the middle
    play(from: 0, to: 20)
    #expect(view.start == 0)
    play(from: 20, to: 40)
    #expect(abs(view.x(40) - 500) < 1)
    // zooming keeps the playhead where it is, wherever the pointer is
    view.zoom(2, at: 100)
    #expect(abs(view.x(40) - 500) < 1)
    // looking elsewhere stops it, until a jump
    view.scroll(400)
    let there = view.start
    play(from: 40, to: 42)
    #expect(view.start == there)
    view.reveal(42)
    view.keepUp(with: 42, after: 1.0 / 60)
    #expect(abs(view.x(42) - 500) > 50, "it's eased back, not thrown")
    play(from: 42, to: 44)
    #expect(abs(view.x(44) - 500) < 1)
    // and it stops at the end
    play(from: 180, to: 200)
    #expect(view.start == 175)
    view.follows = false
    play(from: 0, to: 60)
    #expect(view.start == 175)
}

@Test func moments() {
    #expect(moment("1:02.5") == Ticks(seconds: 62.5))
    #expect(moment("1:00:00") == Ticks(seconds: 3_600))
    #expect(moment("7.25") == Ticks(seconds: 7.25))
    #expect(["", "x", "1:", "-3", "1:2:3:4", "nan"].map { moment($0) } == [nil, nil, nil, nil, nil, nil])
    #expect(text(Ticks(seconds: 62.5)) == "1:02.500")
}

/// A document with a track in it, half a second long.
@MainActor func withTrack(_ body: @MainActor (Document) async throws -> Void) async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        try await body(document)
    }
}

@MainActor @Test func lanesAndMarkers() async throws {
    try await withTrack { document in
        // the first makes a lane for itself, all in one step
        document.addMarker(at: 0.1)
        #expect(document.lanes.map(\.name) == ["Cues"] && document.markers.count == 1)
        document.undo()
        #expect(document.lanes.isEmpty && document.markers.isEmpty)
        document.redo()
        document.addMarker(at: 0.1)
        #expect(document.markers.count == 1, "one on top of another can't be seen")

        document.addLane(following: StemType.all.first { $0.id == "snare" })
        document.addLane()
        #expect(document.lanes.map(\.name) == ["Cues", "Snare", "Lane 3"])
        #expect(document.lanes[1].colour == Colours.stem("snare"))
        document.move(document.lanes[2], by: -1)
        #expect(document.lanes.map(\.name) == ["Cues", "Lane 3", "Snare"])
        document.move(document.lanes[0], by: 1)
        #expect(document.lanes.map(\.name) == ["Lane 3", "Cues", "Snare"])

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

@MainActor @Test func lanesGoWithTheirStems() async throws {
    try await withTrack { document in
        let types = ["kick", "snare", "kick"].map { id in StemType.all.first { $0.id == id }! }
        document.addLane()
        for type in types { document.addLane(following: type) }
        #expect(document.lanes.map(\.name) == ["Cues", "Kick", "Snare", "Kick 2"])
        let kick = try #require(document.stems.first { $0.type?.id == "kick" })
        @MainActor func names(_ place: Document.LanePlace) -> [String] { document.lanes(at: place).map(\.name) }
        #expect(names(.stem(kick.id)) == ["Kick", "Kick 2"])
        #expect(names(.top) == ["Cues", "Snare"], "there's no snare in this song")
        // up and down among those it's with
        document.move(document.lanes[3], by: -1)
        #expect(names(.stem(kick.id)) == ["Kick 2", "Kick"])

        // two drums are shown together, and folded their lanes stay
        let bass = try #require(document.stems.first { $0.type?.id == "bass" })
        document.setType(StemType.all.first { $0.id == "drums" }, of: [bass])
        let folds = document.foldsDrums
        document.foldsDrums = false
        #expect(names(.stem(bass.id)) == ["Snare"] && names(.stem(kick.id)) == ["Kick 2", "Kick"])
        document.foldsDrums = true
        #expect(names(.drums) == ["Kick 2", "Kick", "Snare"] || names(.drums) == ["Kick 2", "Snare", "Kick"])
        #expect(names(.top) == ["Cues"])
        document.foldsDrums = folds

        // the second kick is a shade of the first
        let kicks = document.lanes.filter { $0.item[.stemType] == "kick" }.map(\.colour)
        #expect(kicks == [0, 1].map { Colours.lane(Colours.stem("kick")!, $0) } && kicks[0] != kicks[1])

        // some markers can go to a new lane, with the same stem
        for time in [0.1, 0.2] { document.addMarker(at: time, in: document.lanes.first { $0.name == "Snare" }!.id) }
        document.moveMarkersToNewLane()
        let made = try #require(document.lanes.first { $0.name == "Snare 2" })
        #expect(made.item[.stemType] == "snare" && document.markers.map(\.lane).filter { $0 == made.id }.count == 1)
        #expect(document.laneToName == made.id && document.undoLabel == "Move marker to a new lane")
        document.undo()
        #expect(document.lanes.count == 4 && document.markers.count == 2)

        let lane = try #require(document.lanes.first { $0.name == "Snare" })
        document.unlink(lane)
        #expect(names(.top) == ["Cues", "Snare"])
        #expect(document.lanes.first { $0.name == "Snare" }?.colour == lane.colour)
    }
}

@MainActor @Test func lanesOnlyShowWhereTheyAreUsed() async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        document.offer([tracks])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let list = try #require(document.lists.first)
        let ids = document.rows(in: list).map(\.id)
        @MainActor func names() -> [String] { document.lanes(at: .top).map(\.name) }
        document.addMarker(at: 0.1)
        document.addMarker(at: 0.2, in: document.addLane())
        #expect(names() == ["Cues", "Lane 2"])

        document.selection = ids[1]
        #expect(names().isEmpty && document.lanes.count == 2, "nothing in them yet")
        document.addMarker(at: 0.1)
        #expect(names() == ["Lane 2"], "the lane that was chosen, not a new one")
        document.removeMarkers()
        #expect(document.markers.isEmpty && names() == ["Lane 2"], "it doesn't go as its last marker does")
        document.addMarker(at: 0.1, in: document.lanes[0].id)
        document.selection = ids[0]
        document.selection = ids[1]
        #expect(names() == ["Cues"] && document.chosenLane == document.lanes[0].id)
        let was = document.showsEmptyLanes
        defer { document.showsEmptyLanes = was }
        document.showsEmptyLanes = true
        #expect(names() == ["Cues", "Lane 2"])
        document.showsEmptyLanes = false
        #expect(names() == ["Cues"])
        document.show(document.lanes[1])
        #expect(names() == ["Cues", "Lane 2"])
        document.selection = ids[0]
        #expect(names() == ["Cues", "Lane 2"])
        document.selection = ids[1]
        document.addMarker(inLane: 1)
        #expect(names() == ["Cues", "Lane 2"], "one that's given a marker is shown")
    }
}

@MainActor @Test func markersCanBeDraggedToAStem() async throws {
    try await withTrack { document in
        document.addLane()
        document.addLane(following: StemType.all.first { $0.id == "kick" })
        document.view.resize(500)
        let kick = try #require(document.stems.first { $0.type?.id == "kick" })
        // one at the top, and one under a stem 70 points further down
        let (top, under) = (LanesView(document), LanesView(document))
        (top.place, under.place) = (.top, .stem(kick.id))
        let all = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 130))
        let window = NSWindow(contentRect: all.frame, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = all
        top.frame = NSRect(x: 0, y: 100, width: 500, height: 30)
        under.frame = NSRect(x: 0, y: 0, width: 500, height: 30)
        all.addSubview(top)
        all.addSubview(under)
        @MainActor func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: 130 - y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        @MainActor func drag(_ view: LanesView, _ from: (Double, Double), _ to: (Double, Double)) {
            view.mouseDown(with: mouse(.leftMouseDown, from.0, from.1))
            view.mouseDragged(with: mouse(.leftMouseDragged, to.0, to.1))
            view.mouseUp(with: mouse(.leftMouseUp, to.0, to.1))
        }
        document.addMarker(at: 0.1, in: document.lanes[0].id)
        drag(top, (100, 15), (150, 115))
        #expect(document.markers[0].lane == document.lanes[1].id)
        #expect((document.markers[0].time.seconds * 1_000).rounded() == 150)
        document.addMarker(at: 0.2, in: document.lanes[0].id)
        drag(top, (260, 5), (120, 125))
        #expect(document.chosenMarkers.count == 2, "it chooses in both")
        drag(under, (150, 115), (170, 60))
        #expect(document.markers.map { ($0.time.seconds * 1_000).rounded() } == [170, 220])
        #expect(document.markers[0].lane == document.lanes[1].id, "between lanes, it stays in its own")
    }
}

@MainActor @Test func sectionsAreTheCueList() async throws {
    try await withTrack { document in
        for time in [0, 0.1, 0.2] { document.addSection(at: time) }
        #expect(document.sections.map(\.number) == ["1", "2", "3"])
        // one between doesn't renumber what may be in a console already
        document.addSection(at: 0.15)
        #expect(document.sections.map(\.number) == ["1", "2", "2.5", "3"])
        document.chosenSection = document.sections[1].id
        document.removeSection()
        #expect(document.sections.map(\.number) == ["1", "2.5", "3"])
        let row = document.markerRows(markers: true, sections: true, matching: "")[2]
        #expect(document.change(row, .number, to: "10") && document.sections[2].number == "10")
        #expect(document.sheet?.sections.map(\.number) == ["1", "2.5", "10"])
        document.addMarker(at: 0.3, in: document.addLane(following: StemType.all.first { $0.id == "snare" }))
        let snare = document.markerRows(markers: true, sections: false, matching: "")[0]
        for lane in document.lanes {
            let only = document.markerRows(markers: true, sections: false, lanes: [lane.id], matching: "")
            #expect(only.map(\.id) == document.markers.filter { $0.lane == lane.id }.map(\.id))
        }
        #expect(snare.name.isEmpty && snare.shownName == "Snare")
    }
}

@MainActor @Test func waveformsStayInTheProject() async throws {
    try await withTrack { document in
        for stem in document.stems { await document.readPeaks(of: stem) }
        #expect(document.peaks.count == 2)
        let saved = try FileManager.default.contentsOfDirectory(atPath: document.url.appending(path: "waveforms").path)
        #expect(!saved.isEmpty && saved.allSatisfy { $0.hasSuffix(".peaks") })
        #expect(document.problems.isEmpty)
    }
}

@MainActor @Test func theMouseWorksOnMarkers() async throws {
    try await withTrack { document in
        document.addLane()
        document.addLane()
        document.view.resize(500)
        let lanes = LanesView(document)
        lanes.frame = NSRect(x: 0, y: 0, width: 500, height: 60)
        let window = NSWindow(contentRect: lanes.frame, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = lanes
        @MainActor func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double, _ flags: NSEvent.ModifierFlags = [])
            -> NSEvent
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
    try await withTrack { document in
        var changes: [Change] = []
        for lane in 0..<8 {
            document.addLane()
            for place in 0..<250 {
                changes.append(
                    Change(new: .marker).setting(.track, document.track!.id).setting(.lane, document.lanes[lane].id)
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
            // the quickest, as the other checks are running beside it
            let took = (0..<10).map { _ in
                ContinuousClock().measure { lanes.cacheDisplay(in: lanes.bounds, to: picture) }
            }.min()!
            print("2,000 markers, \(chosen.count) chosen, drawn in \(took)")
            #expect(took < .milliseconds(100))
        }
    }
}

@MainActor @Test func theEndsGive() async throws {
    // somebody who has asked for less movement doesn't get this
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return }
    let view = Viewport()
    view.resize(1_000)
    view.length = 100
    // nothing to scroll, so nothing gives
    view.drag(-100)
    #expect(view.start == 0)

    view.zoom(2, at: 0)
    view.grab()
    view.drag(-100)
    let first = view.pull
    view.drag(-100)
    #expect(first < 0 && first > -100 && view.pull < first && view.pull - first > first, "it gives less and less")
    #expect(view.start < 0)
    // the way back is the way it came, then along
    view.drag(200)
    #expect(abs(view.start) < 1e-9)
    view.drag(100)
    #expect(abs(view.start - 5) < 1e-9)

    // it goes back when it's let go, and can be caught on the way
    view.scroll(to: 50)
    view.drag(300)
    view.release()
    view.step(0.06)
    view.grab()
    let caught = view.pull
    #expect(caught > 0)
    view.step(0.1)
    #expect(view.pull == caught)
    view.release()
    // by itself, this time
    try await wait { view.pull != 0 }
    #expect(view.start == 50)

    // a flick bounces once
    view.grab()
    view.coast(40, over: 1.0 / 120)
    view.step(0.05)
    #expect(view.pull > 0)
    view.step(1)
    view.coast(5, over: 1.0 / 120)
    #expect(view.pull == 0 && view.start == 50)
}

@MainActor @Test func sectionsFollowOn() async throws {
    try await withTrack { document in
        document.addSection(at: 0)
        document.addSection(at: 0.2)
        document.addSection(at: 0.4)
        #expect(document.sections.map(\.name) == ["Section 1", "Section 2", "Section 3"])
        #expect(document.sections.map(\.range) == [0..<0.2, 0.2..<0.4, 0.4..<0.5])
        document.addSection(at: 0.2)
        #expect(document.sections.count == 3 && document.chosenSection == document.sections[1].id)
        // a start stays between its neighbours'
        document.change(document.sections[1], time: Ticks(seconds: 0.9))
        #expect(document.sections[1].time == Ticks(seconds: 0.39))
        #expect(document.undoLabel == "Move Section 2")
        document.undo()
        document.change(document.sections[1], name: " Chorus ")
        #expect(document.sections[1].name == "Chorus")

        // choosing one thing lets go of the other
        document.addMarker(at: 0.1)
        #expect(document.chosenSection == nil && document.chosenMarkers.count == 1)
        document.chosenSection = document.sections[1].id
        #expect(document.chosenMarkers.isEmpty)
        document.removeSection()
        #expect(document.sections.map(\.range) == [0..<0.4, 0.4..<0.5])
    }
}

@MainActor @Test func loopsGoRoundWhatIsChosen() async throws {
    try await withTrack { document in
        // nothing chosen and no sections: the whole track
        document.toggleLoop()
        #expect(document.transport.loop == 0..<0.5)
        document.toggleLoop()
        #expect(document.transport.loop == nil && document.lastLoop == 0..<0.5, "it's still there, in grey")
        document.clearLoop()
        #expect(document.lastLoop == nil)

        document.addSection(at: 0.1)
        document.addSection(at: 0.3)
        document.chosenSection = document.sections[0].id
        document.toggleLoop()
        #expect(document.transport.loop == 0.1..<0.3)
        // something else chosen moves it, and the same again turns it off
        document.chosenSection = document.sections[1].id
        document.toggleLoop()
        #expect(document.transport.loop == 0.3..<0.5)
        document.toggleLoop()
        #expect(document.transport.loop == nil)

        document.addMarker(at: 0.15)
        document.toggleLoop()
        #expect(document.transport.loop == 0.3..<0.5, "one marker has no length, so it's the last loop")
        document.addMarker(at: 0.45)
        document.chooseAllMarkers()
        document.toggleLoop()
        #expect(document.transport.loop == 0.15..<0.45)
        document.remove(document.track!)
        #expect(document.transport.loop == nil)
    }
}

@MainActor @Test func notesAreKeptInOrder() async throws {
    try await withTrack { document in
        document.addNote("Louder", at: 0.3)
        document.addNote(" New key ", at: nil)
        document.addNote("Watch the count", at: 0.1)
        document.addNote("  ", at: 0.2)
        #expect(document.notes.map(\.text) == ["New key", "Watch the count", "Louder"])
        #expect(document.notes.map { $0.time?.seconds } == [nil, 0.1, 0.3])
        document.setDone(true, document.notes[1])
        #expect(document.notes.map(\.isDone) == [false, true, false])
        document.change(document.notes[2], text: "Quieter")
        document.remove(document.notes[0])
        #expect(document.notes.map(\.text) == ["Watch the count", "Quieter"])
        document.undo()
        #expect(document.notes.count == 3)
    }
}

@MainActor @Test func theMarkerList() async throws {
    try await withTrack { document in
        document.addMarker(at: 0.3)
        document.addMarker(at: 0.1)
        document.addSection(at: 0)
        document.addSection(at: 0.2)
        document.chosenSection = nil
        @MainActor func rows(_ search: String = "", markers: Bool = true) -> [MarkerRow] {
            document.markerRows(markers: markers, sections: true, matching: search)
        }
        #expect(rows().map(\.isSection) == [true, false, true, false])
        #expect(rows().map(\.bar) == [nil, nil, nil, nil] && rows(markers: false).count == 2)
        document.change(rows()[1], .name, to: "Blackout")
        document.change(rows()[1], .number, to: "12")
        #expect(rows("black").map(\.number) == ["12"] && rows("cues").count == 2 && rows("x").isEmpty)
        #expect(!document.change(rows()[1], .time, to: "soon"))
        #expect(document.change(rows()[1], .time, to: "0:00.250"))
        #expect(document.markers[0].time == Ticks(seconds: 0.25))

        let keeper = MarkerTableKeeper(document)
        // or it's sorted as the last run left it
        keeper.table.autosaveName = nil
        keeper.table.sortDescriptors = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = keeper.scroll
        @MainActor func show() {
            let chosen = document.chosenMarkers.union([document.chosenSection].compactMap(\.self))
            keeper.show(rows(), chosen: chosen, hasGrid: false)
        }
        // what's chosen in one is chosen in the other
        document.chosenMarkers = [document.markers[0].id]
        show()
        #expect(keeper.rows.map(\.name) == ["Section 1", "Section 2", "Blackout", ""])
        #expect(keeper.table.selectedRowIndexes == [2])
        keeper.table.selectRowIndexes([1], byExtendingSelection: false)
        #expect(document.chosenSection == document.sections[1].id && document.chosenMarkers.isEmpty)
        keeper.table.selectRowIndexes([2, 3], byExtendingSelection: false)
        #expect(document.chosenMarkers.count == 2 && document.chosenSection == nil)
        document.setColourOfChosen("#123456")
        #expect(rows().filter { $0.colour == "#123456" }.count == 2)
        document.undo()
        #expect(rows().filter { $0.colour == "#123456" }.isEmpty)

        // typing in it, with something changing part way
        keeper.edit(2, .name)
        let field = try #require(window.firstResponder as? NSTextView)
        field.string = "House up"
        document.addMarker(at: 0.4)
        show()
        #expect(keeper.rows.count == 4)
        window.makeFirstResponder(nil)
        #expect(document.markers[0].name == "House up")
        show()
        #expect(keeper.rows.map(\.name) == ["Section 1", "Section 2", "House up", "", ""])

        keeper.table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: false)]
        #expect(keeper.rows.map(\.name) == ["Section 2", "Section 1", "House up", "", ""])
        document.chosenMarkers = [document.markers[0].id]
        show()
        keeper.table.delete(nil)
        #expect(document.markers.count == 2 && document.undoLabel == "Delete marker")
    }
}

/// Half a second of silence, on whatever this computer plays through.
@MainActor @Test(.enabled(if: AudioDevice.system() != nil)) func aLoopGoesRoundUntilItIsTurnedOff() async throws {
    try await withTrack { document in
        let transport = document.transport
        let end = ContinuousClock.now + .seconds(15)
        try await wait { transport.length == 0 && .now < end }
        transport.play()
        // all of the track has been read by now, so this has to be read again
        document.loop(0.1..<0.3)
        // an output can take a while to start, and its clock wavers a little
        let started = ContinuousClock.now + .seconds(15)
        try await wait { transport.position < 0.15 && .now < started }
        // the playhead moves as it plays, not only once it has stopped
        document.view.resize(500)
        let playhead = PlayheadView(document)
        playhead.frame = NSRect(x: 0, y: 0, width: 500, height: 100)
        var places: Set<Double> = []
        for _ in 0..<5 {
            playhead.frame(at: CACurrentMediaTime())
            if let place = playhead.place { places.insert(place) }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(places.count > 2)
        // several times round, never leaving it
        for _ in 0..<100 {
            let position = transport.position
            guard transport.isPlaying, position >= 0.1, position < 0.3 else {
                Issue.record("at \(position), playing: \(transport.isPlaying)")
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        document.toggleLoop()
        #expect(transport.loop == nil)
        let last = ContinuousClock.now + .seconds(15)
        try await wait { transport.isPlaying && .now < last }
        #expect(!transport.isPlaying && transport.position == transport.length)
    }
}

/// Half a second of silence, as above.
@MainActor @Test(.enabled(if: AudioDevice.system() != nil)) func spacePlaysTheTrackJustChosen() async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        document.offer([tracks])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let transport = document.transport
        let window = try #require(ProjectWindow(document) { _ in }.window as? PlayingWindow)
        @MainActor func space(isARepeat: Bool = false) throws {
            window.sendEvent(
                try #require(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: " ",
                        charactersIgnoringModifiers: " ", isARepeat: isARepeat, keyCode: 49)))
        }
        @MainActor func play(past place: Double) async throws {
            // or a slow computer gets to the end before it looks
            transport.loop = 0..<0.4
            try space()
            let end = ContinuousClock.now + .seconds(15)
            try await wait { !(transport.isPlaying && transport.position > place) && .now < end }
            #expect(transport.isPlaying)
        }
        try await play(past: 0.1)
        try space(isARepeat: true)
        #expect(transport.isPlaying, "holding it down is one press")

        // the next track starts from its beginning, not from where this one was
        document.selection = document.rows(in: try #require(document.lists.first))[1].id
        #expect(!transport.isPlaying && transport.position == 0)
        try await play(past: 0)
        try space()
        #expect(!transport.isPlaying)

        // while something's being typed it's only a space
        let field = NSTextField(frame: NSRect(x: 300, y: 300, width: 100, height: 20))
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        try space()
        #expect(!transport.isPlaying && field.currentEditor() != nil)
        // a click in it goes on typing, and one anywhere else finishes
        window.finishTyping(clickedAt: field.convert(NSPoint(x: 50, y: 10), to: nil))
        #expect(field.currentEditor() != nil)
        window.finishTyping(clickedAt: field.convert(NSPoint(x: 50, y: 60), to: nil))
        #expect(field.currentEditor() == nil)
    }
}

@MainActor @Test func aTrackHasATimecode() async throws {
    try await withTrack { document in
        #expect(document.readout(at: 9.25) == "00:09:06" && document.readout(at: 187, hasFrames: false) == "03:07")
        #expect(document.startTimecode.description == "00:00:00:00" && document.frameRate == .fps25)
        #expect(!document.setStartTimecode("01:00:00:25") && !document.setStartTimecode("soon"))
        #expect(document.setStartTimecode(" 01:00:00:24"))
        #expect(document.undoLabel == "Change start timecode" && document.transport.start == document.startTimecode)
        #expect(document.timecode(at: 0.04).description == "01:00:01:00")
        document.setFrameRate(.fps24)
        #expect(document.startTimecode.description == "01:00:00:00", "there's no frame 24 any more")
        document.undo()
        #expect(document.startTimecode.description == "01:00:00:24")
        document.addMarker(at: 0.2)
        let row = document.markerRows(markers: true, sections: false, matching: "")[0]
        #expect(row.timecode == "01:00:01:04")
    }
}

@MainActor @Test func timecodeSettingsAreKept() throws {
    let name = "markery-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let out = TimecodeOut(defaults)
    #expect(!out.sendsAnything && out.ltcLevel == 0.5)
    out.ltcOutput = 0
    out.ltcLevel = 0.25
    out.settings.address = "nowhere"
    out.settings.sendsArtNet = true
    #expect(out.problem == "nowhere isn't an IP address.")
    let again = TimecodeOut(defaults)
    #expect(again.ltcOutput == 0 && again.ltcLevel == 0.25 && again.settings == out.settings)
    out.settings.sendsArtNet = false
    #expect(out.problem == nil)
}

/// The last to play has the timecode, and a player that's closed never does.
@MainActor @Test(.enabled(if: AudioDevice.system() != nil)) func timecodeFollowsWhatIsPlaying() async throws {
    try await withTrack { document in
        try await withTrack { other in
            let end = ContinuousClock.now + .seconds(15)
            try await wait { document.transport.length * other.transport.length == 0 && .now < end }
            document.loop(0..<0.5)
            document.transport.play()
            #expect(document.transport.isSendingTimecode)
            // moving about in another project leaves it be
            other.transport.seek(to: 0.2)
            #expect(document.transport.isSendingTimecode && !other.transport.isSendingTimecode)
            other.transport.play()
            #expect(other.transport.isSendingTimecode && !document.transport.isSendingTimecode)
            other.close()
            #expect(!other.transport.isSendingTimecode)
            document.transport.pause()
        }
    }
}

@MainActor @Test func theBeatGrid() async throws {
    try await withTrack { document in
        document.addMarker(at: 0.25)
        document.addMarker(at: 0.33)
        document.addTempo(at: 0)
        #expect(document.tempo.points.map(\.bpm) == [120] && document.undoLabel == "Add beat grid")
        #expect(document.chosenTempo != nil && document.tempoAsked == document.chosenTempo)
        #expect(document.chosenMarkers.isEmpty, "Delete would take both")
        let bars = document.markerRows(markers: true, sections: false, matching: "").map(\.bar)
        #expect(bars == ["1.1.50", "1.1.66"] && document.tempo.text(at: 2.5) == "2.2")

        // what's on the grid goes with it, and the rest stays, in one step
        var point = document.tempo.points[0]
        point.bpm = 240
        document.change(point, keepsBeats: true)
        #expect(document.markers.map(\.time) == [Ticks(seconds: 0.125), Ticks(seconds: 0.33)])
        document.undo()
        #expect(document.markers[0].time == Ticks(seconds: 0.25) && document.tempo.points[0].bpm == 120)

        // things snap to the lines that can be seen
        document.view.resize(400)
        #expect(document.step == .beats(32), "finer the closer it is")
        document.view.resize(50)
        #expect(document.step == .beats(4))
        #expect(document.snap(Ticks(seconds: 0.13), within: 0.02) == Ticks(seconds: 0.125))
        #expect(document.snap(Ticks(seconds: 0.13), within: 0.02, toGrid: false) == Ticks(seconds: 0.13))
        document.snaps = false
        #expect(document.snap(Ticks(seconds: 0.13), within: 0.02) == Ticks(seconds: 0.13))
        document.snaps = true
        document.setSnaps(false, to: .beats)
        #expect(document.snap(Ticks(seconds: 0.13), within: 0.02) == Ticks(seconds: 0.13))
        document.addMarker(at: 0.14)
        document.chosenMarkers = []
        #expect(document.snap(Ticks(seconds: 0.13), within: 0.02) == Ticks(seconds: 0.14))
        document.setSnaps(false, to: .markers)
        #expect(document.snap(Ticks(seconds: 0.13), within: 0.02) == Ticks(seconds: 0.13))
        for target in Document.SnapTarget.allCases { document.setSnaps(true, to: target) }
        document.undo()
        document.chooseAllMarkers()
        document.snapMarkersToGrid()
        #expect(document.markers.map(\.time) == [Ticks(seconds: 0.25), Ticks(seconds: 0.375)])
        #expect(document.undoLabel == "Snap marker to grid")

        // a second goes on the nearest beat, and only the first has to have a
        // time signature
        document.addTempo(at: 0.45)
        #expect(document.tempo.points.map(\.time) == [Ticks(0), Ticks(seconds: 0.5)])
        #expect(document.tempo.points[1].signature == nil && document.undoLabel == "Add tempo change")
        document.removeTempo()
        #expect(document.tempo.points.count == 1)
    }
}

@MainActor @Test func tappingSetsTheGrid() async throws {
    try await withTrack { document in
        @MainActor func tap(_ start: Double, _ bpm: Double) {
            document.taps = Taps()
            for i in 0..<8 { document.taps.tap(at: start + Double(i) * 60 / bpm) }
            document.finishTapping(isPlaying: true)
        }
        // from the third bar: bar 1 is before it
        tap(4.1, 120)
        #expect(document.tempo.points.count == 1 && document.tempo.points[0].bpm == 120)
        #expect(abs(document.tempo.points[0].time.seconds - 0.1) < 1e-6)
        // tapping again puts it right, without moving which beat is the first
        tap(4.62, 120)
        #expect(abs(document.tempo.points[0].time.seconds - 0.12) < 1e-6 && document.tempo.points.count == 1)
        document.undo()
        #expect(abs(document.tempo.points[0].time.seconds - 0.1) < 1e-6)
    }
}

@MainActor @Test func theMouseWorksOnTempos() async throws {
    try await withTrack { document in
        document.addTempo(at: 0)
        document.view.resize(500)
        let strip = TempoView(document)
        strip.frame = NSRect(x: 0, y: 0, width: 500, height: TempoView.height)
        let window = NSWindow(contentRect: strip.frame, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = strip
        var scrubbed: Double?
        @MainActor func drag(_ from: Double, _ to: Double, _ flags: NSEvent.ModifierFlags = []) {
            @MainActor func mouse(_ type: NSEvent.EventType, _ x: Double) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: 10), modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            strip.mouseDown(with: mouse(.leftMouseDown, from))
            strip.mouseDragged(with: mouse(.leftMouseDragged, to))
            scrubbed = document.transport.scrub
            strip.mouseUp(with: mouse(.leftMouseUp, to))
        }
        // half a second across 500 points: the second sixteenth is at 125
        drag(125, 100, [.option, .command])
        #expect(document.tempo.points[0].bpm == 150 && document.undoLabel == "Change tempo")
        drag(10, 60, .command)
        #expect(abs(document.tempo.points[0].time.seconds - 0.05) < 1e-6 && document.undoLabel == "Move tempo")
        // anywhere else moves the playhead
        drag(300, 400)
        #expect(scrubbed.map { abs($0 - 0.4) < 1e-3 } == true && document.undoLabel == "Move tempo")
    }
}

/// Zoomed in past the end of a stem that's shorter than its track.
@MainActor @Test func aWaveformPastItsEnd() async throws {
    try await withTrack { document in
        for stem in document.stems { await document.readPeaks(of: stem) }
        let stem = document.stems[0]
        let peaks = try #require(document.peaks(of: stem))
        let view = WaveView(document)
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 800, height: 40), styleMask: [], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil }
        document.view.resize(800)
        document.view.length = 600
        document.view.fit()
        document.view.zoom(200, at: 400)
        document.view.scroll(to: 500)
        view.show(peaks, of: "short", colour: nil)
        #expect(view.layer?.sublayers?.contains { !$0.isHidden } != true, "nothing of it is there")
    }
}
