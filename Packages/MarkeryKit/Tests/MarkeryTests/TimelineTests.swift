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
    try await withSong { document in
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
    try await withSong { document in
        // nothing chosen and no sections: the whole song
        document.toggleLoop()
        #expect(document.transport.loop == 0..<0.5)
        document.toggleLoop()
        #expect(document.transport.loop == nil)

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
        document.remove(document.song!)
        #expect(document.transport.loop == nil)
    }
}

@MainActor @Test func notesAreKeptInOrder() async throws {
    try await withSong { document in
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

/// Half a second of silence, on whatever this computer plays through.
@MainActor @Test(.enabled(if: AudioDevice.system() != nil)) func aLoopGoesRoundUntilItIsTurnedOff() async throws {
    try await withSong { document in
        let transport = document.transport
        let end = ContinuousClock.now + .seconds(15)
        try await wait { transport.length == 0 && .now < end }
        transport.play()
        // all of the song has been read by now, so this has to be read again
        document.loop(0.1..<0.3)
        // an output can take a while to start, and its clock wavers a little
        let started = ContinuousClock.now + .seconds(15)
        try await wait { transport.position < 0.15 && .now < started }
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

@MainActor @Test func theBeatGrid() async throws {
    try await withSong { document in
        document.addMarker(at: 0.25)
        document.addMarker(at: 0.33)
        document.addTempo(at: 0)
        #expect(document.tempo.points.map(\.bpm) == [120] && document.undoLabel == "Add beat grid")
        #expect(document.chosenTempo != nil && document.tempoAsked == document.chosenTempo)
        #expect(document.chosenMarkers.isEmpty, "Delete would take both")

        // what's on the grid goes with it, and the rest stays, in one step
        var point = document.tempo.points[0]
        point.bpm = 240
        document.change(point, keepsBeats: true)
        #expect(document.markers.map(\.time) == [Ticks(seconds: 0.125), Ticks(seconds: 0.33)])
        document.undo()
        #expect(document.markers[0].time == Ticks(seconds: 0.25) && document.tempo.points[0].bpm == 120)

        // things snap to the lines that can be seen
        document.view.resize(100)
        #expect(document.step == .beats(4))
        #expect(document.snap(Ticks(seconds: 0.13), within: 0.02) == Ticks(seconds: 0.125))
        #expect(document.snap(Ticks(seconds: 0.13), within: 0.02, toGrid: false) == Ticks(seconds: 0.13))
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
    try await withSong { document in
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
    try await withSong { document in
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
