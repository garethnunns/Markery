import AppKit
import MarkeryModel
import Testing

@testable import Markery

private func times(_ markers: [Marker]) -> [Double] { markers.map { ($0.time.seconds * 1_000).rounded() / 1_000 } }

/// A bar of kicks at 120 in a cue stack, chosen.
@MainActor private func withKicks(_ body: @MainActor (Document) async throws -> Void) async throws {
    try await withTrack { document in
        document.edit(
            "Tempo",
            [
                Change(new: .tempo).setting(.track, document.track!.id).setting(.time, Ticks(0)).setting(.bpm, 120.0)
            ])
        document.addStack()
        #expect(document.lanes[0].isStack && document.lanes[0].name == "Cue Stack")
        for time in [0, 0.5, 1.5] { document.addMarker(at: time) }
        document.chooseAllMarkers()
        try await body(document)
    }
}

@MainActor @Test func aPatternGoesRound() async throws {
    try await withKicks { document in
        #expect(document.markers.allSatisfy { abs($0.length - 0.25) < 0.001 }, "half a beat if nobody has said")
        #expect(document.canRepeat)
        document.repeatChosen()
        let pattern = try #require(document.patterns.all.first)
        #expect(pattern.length.seconds == 2 && pattern.end.seconds == 4, "a whole bar, twice")
        #expect(times(document.repeats) == [2, 2.5, 3.5])
        #expect(!document.canRepeat, "it's in one already")

        document.setEnd(Ticks(seconds: 9), of: pattern)
        #expect(document.repeats.count == 3 + 3 + 3 + 2)
        // all of them, from the first
        document.chosenMarkers = [document.markers[1].id]
        document.moveMarkers(by: Ticks(seconds: 0.25))
        #expect(times(Array(document.repeats.prefix(3))) == [2, 2.75, 3.5])
        document.undo()

        // as good as any others from there on
        let sheet = try #require(document.sheet)
        #expect(sheet.lanes[0].markers.count == 14 && sheet.lanes[0].isStack)
        #expect(sheet.lanes[0].markers.allSatisfy { $0.length != nil })

        // what's added to a repeat goes in the first
        document.addMarker(at: 5)
        #expect(times(document.markers) == [0, 0.5, 1, 1.5])

        document.setRound(2, of: document.patterns.all[0])
        #expect(times(Array(document.repeats.prefix(3))) == [1, 1.5, 2])
        document.undo()

        document.removeRepeats(document.patterns.all[0])
        #expect(document.repeats.isEmpty && document.markers.count == 4)
        document.undo()
        document.chooseAllMarkers()
        document.removeMarkers()
        #expect(document.patterns.all.isEmpty && document.repeats.isEmpty, "nothing left to repeat")
        document.undo()
        #expect(document.patterns.all.count == 1)
    }
}

@MainActor @Test func aPatternCanHaveABreak() async throws {
    try await withKicks { document in
        document.repeatChosen()
        document.setEnd(Ticks(seconds: 10), of: document.patterns.all[0])
        document.leaveOut(0, of: document.patterns.all[0])
        #expect(document.patterns.all.count == 1, "the hits are there")
        document.leaveOut(2, of: document.patterns.all[0])
        #expect(
            document.patterns.all.map(\.time.seconds) == [0, 6] && document.patterns.all.map(\.end.seconds) == [4, 10])
        #expect(times(document.repeats) == [2, 2.5, 3.5, 6, 6.5, 7.5, 8, 8.5, 9.5])
        #expect(document.undoLabel == "Leave a break in Cue Stack")

        // the rest still follows the first
        document.chosenMarkers = [document.markers[2].id]
        document.moveMarkers(by: Ticks(seconds: -0.5))
        #expect(times(document.repeats).suffix(3) == [8, 8.5, 9])
        document.undo()

        // on its own, and with the hits
        document.slide(document.patterns.all[1], by: Ticks(seconds: 1))
        #expect(document.markers[0].time == Ticks(0) && document.repeats.last!.time.seconds == 10.5)
        document.slide(document.patterns.all[0], by: Ticks(seconds: 1))
        #expect(times(document.markers) == [1, 1.5, 2.5] && document.patterns.all[0].end.seconds == 5)

        document.separate(document.patterns.all[1])
        #expect(document.patterns.all.count == 1 && document.markers.count == 9)
        #expect(times(document.markers).suffix(3) == [9, 9.5, 10.5])
        document.undo()
        document.separate(document.patterns.all[0])
        #expect(document.patterns.all.isEmpty && document.markers.count == 12 && document.repeats.isEmpty)
    }
}

@MainActor @Test func aPatternKeepsToAFasterTempo() async throws {
    try await withKicks { document in
        document.repeatChosen()
        document.setLength(Ticks(seconds: 0.1), of: [document.markers[0].id])
        var point = document.tempo.points[0]
        point.bpm = 60
        document.change(point, keepsBeats: true)
        #expect(times(document.markers) == [0, 1, 3] && times(document.repeats) == [4, 5, 7])
        #expect(abs(document.markers[0].length - 0.2) < 0.001 && document.patterns.all[0].end.seconds == 8)
    }
}

@MainActor @Test func aPatternIsDraggedOut() async throws {
    try await withKicks { document in
        let snaps = document.snaps
        document.snaps = false
        defer { document.snaps = snaps }
        document.repeatChosen()
        let view = LanesView(document)
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 1_000, height: 30), styleMask: [], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        document.view.resize(1_000)
        document.view.length = 20
        document.view.fit()
        @MainActor func event(_ kind: NSEvent.EventType, _ time: Double, _ y: Double) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: kind, location: view.convert(NSPoint(x: document.view.x(time), y: y), to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1))
        }
        // by its end, following before it's let go
        view.mouseDown(with: try event(.leftMouseDown, 4, 4))
        view.mouseDragged(with: try event(.leftMouseDragged, 8, 4))
        #expect(document.repeats.count == 9 && document.patterns.all[0].end.seconds > 7.9)
        #expect(document.project.all(.pattern)[0][.end]?.seconds == 4)
        view.mouseUp(with: try event(.leftMouseUp, 8, 4))
        #expect(abs((document.project.all(.pattern)[0][.end]?.seconds ?? 0) - 8) < 0.03)
        // by its top, with its hits
        view.mouseDown(with: try event(.leftMouseDown, 3, 4))
        view.mouseDragged(with: try event(.leftMouseDragged, 4, 4))
        view.mouseUp(with: try event(.leftMouseUp, 4, 4))
        #expect(
            abs(document.markers[0].time.seconds - 1) < 0.03 && abs(document.patterns.all[0].time.seconds - 1) < 0.03)
        document.undo()
        // a hit in a repeat moves the first
        document.chosenMarkers = []
        view.mouseDown(with: try event(.leftMouseDown, 2.55, 18))
        #expect(document.chosenMarkers == [document.markers[1].id])
        view.mouseDragged(with: try event(.leftMouseDragged, 2.8, 18))
        view.mouseUp(with: try event(.leftMouseUp, 2.8, 18))
        #expect(abs(document.markers[1].time.seconds - 0.75) < 0.03, "and not to where the repeat is")
        window.contentView = nil
    }
}

/// All with the mouse: drawn, repeated and dragged out.
@MainActor @Test func aCueStackIsDrawn() async throws {
    try await withKicks { document in
        document.removeMarkers()
        let lane = document.lanes[0].id
        let snaps = document.snaps
        document.snaps = true
        defer { document.snaps = snaps }
        let view = LanesView(document)
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 1_000, height: 30), styleMask: [], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil }
        // an edit makes it as long as the track again
        @MainActor func fit() {
            document.view.resize(1_000)
            document.view.length = 20
            document.view.fit()
        }
        fit()
        @MainActor func drag(
            _ from: Double, _ to: Double, _ flags: NSEvent.ModifierFlags = [], y: Double = 18
        ) throws {
            for (kind, x) in [(NSEvent.EventType.leftMouseDown, from), (.leftMouseDragged, to), (.leftMouseUp, to)] {
                if kind == .leftMouseDragged, from == to { continue }
                fit()
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: kind, location: view.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: flags,
                        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                        pressure: 1))
                switch kind {
                case .leftMouseDown: view.mouseDown(with: event)
                case .leftMouseDragged: view.mouseDragged(with: event)
                default: view.mouseUp(with: event)
                }
            }
        }
        let x = { @MainActor (time: Double) in
            fit()
            return document.view.x(time)
        }
        try drag(x(2.01), x(2.49))
        try drag(x(3.5), x(3.01))
        #expect(times(document.markers) == [2, 3] && document.markers.allSatisfy { abs($0.length - 0.5) < 0.001 })
        #expect(document.chosenMarkers == [document.markers[1].id] && document.undoLabel == "Add hit")
        fit()
        // choosing any of them offers the whole bar
        let offered = try #require(document.offeredPattern)
        #expect(offered.time.seconds == 2 && offered.end.seconds == 4 && offered.lane == lane)
        #expect(view.pointer(at: NSPoint(x: x(4) + 10, y: 18)) == .resizeLeftRight)
        #expect(view.pointer(at: NSPoint(x: x(12), y: 18)) == .crosshair)
        // a click goes round again, and again
        try drag(x(4) + 10, x(4) + 10)
        #expect(document.patterns.all.map(\.end.seconds) == [6] && times(document.repeats) == [4, 5])
        try drag(x(6) + 10, x(6) + 10)
        #expect(document.patterns.all.map(\.end.seconds) == [8])
        document.undo()
        document.undo()
        #expect(document.patterns.all.isEmpty && document.repeats.isEmpty)
        // or it's dragged as far as it's wanted
        try drag(x(4) + 10, x(10) + 14)
        #expect(document.patterns.all.map(\.end.seconds) == [10] && document.repeats.count == 6)
        try drag(x(10) + 10, x(6) + 10)
        #expect(document.patterns.all.map(\.end.seconds) == [6])
        // fades by the corners of a hit, which are there before it has any
        document.chosenMarkers = [document.markers[0].id]
        try drag(x(2.5) - 3, x(2.27), y: 12)
        #expect(document.markers.map { OwnFades($0.item).fadeOut } == [.beats(0.5), nil], "to a part of a beat")
        #expect(abs(document.markers[0].length - 0.5) < 0.001, "it's as long as it was")
        try drag(x(2) + 3, x(2.25), y: 12)
        #expect(OwnFades(document.markers[0].item) == OwnFades(fadeIn: .beats(0.5), fadeOut: .beats(0.5)))
        // side by side now they meet
        try drag(x(2.25) - 4, x(2.9), y: 12)
        #expect(OwnFades(document.markers[0].item).fadeIn == .beats(0.5), "up to where it starts to go")
        document.useFadesForLane(document.markers[0])
        #expect(OwnFades(document.lanes[0].item) == OwnFades(fadeIn: .beats(0.5), fadeOut: .beats(0.5)))
        #expect(document.markers.allSatisfy { OwnFades($0.item) == OwnFades() })
        document.undo()
        // of all that are chosen, only the one that's dragged
        document.chosenMarkers = Set(document.markers.map(\.id))
        try drag(x(3.5) - 3, x(3.25), y: 12)
        #expect(document.markers.map { OwnFades($0.item).fadeOut } == [.beats(0.5), .beats(0.5)])
        #expect(document.markers.map { OwnFades($0.item).fadeIn } == [.beats(0.5), nil])
        // Shift still chooses
        try drag(x(1), x(3.6), .shift)
        #expect(document.markers.count == 2 && document.chosenMarkers.count == 2)
    }
}

@MainActor @Test func theTimelineMovesAlongAtItsEdge() async throws {
    try await withKicks { document in
        document.repeatChosen()
        let snaps = document.snaps
        document.snaps = false
        defer { document.snaps = snaps }
        let view = LanesView(document)
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 500, height: 30), styleMask: [], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil }
        document.view.resize(500)
        document.view.length = 60
        document.view.fit()
        document.view.zoom(12, at: 0)
        #expect(document.view.start == 0 && abs(document.view.x(4) - 400) < 0.1)
        @MainActor func event(_ kind: NSEvent.EventType, _ x: Double) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: kind, location: view.convert(NSPoint(x: x, y: 4), to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, 400))
        view.mouseDragged(with: try event(.leftMouseDragged, 450))
        view.scrollAtEdge()
        #expect(document.view.start == 0, "not near enough")
        let out = try event(.leftMouseDragged, 540)
        view.mouseDragged(with: out)
        for _ in 0..<20 { view.scrollAtEdge() }
        let start = document.view.start
        #expect(start > 2)
        #expect(abs((document.dragged?.pattern?.end.seconds ?? 0) - (start + 5.4)) < 0.05, "still under the pointer")
        view.mouseUp(with: out)
        #expect(abs(document.patterns.all[0].end.seconds - start - 5.4) < 0.05)
    }
}

@MainActor @Test func aBarWithAnEarlyHitRepeats() async throws {
    try await withKicks { document in
        document.removeMarkers()
        for time in [1.96, 3] { document.addMarker(at: time) }
        document.repeatChosen()
        #expect(times(document.markers) == [1.96, 3] && times(document.repeats) == [3.96, 5])
        let pattern = document.patterns.all[0]
        #expect(abs(document.snapEnd(Ticks(seconds: 8), of: pattern, within: 0.01).seconds - 7.96) < 0.001)
    }
}

@MainActor @Test func aLaneWithPatternsStaysACueStack() async throws {
    try await withTrack { document in
        document.addMarker(at: 0.1)
        #expect(!document.lanes[0].isStack && !document.canRepeat && document.markers[0].length == 0)
        document.setStack(true, document.lanes[0])
        #expect(document.lanes[0].isStack && document.markers[0].length == 0.25, "120 with no beat grid")
        document.addMarker(at: 0.6)
        document.chooseAllMarkers()
        document.repeatChosen()
        // as far apart as they are
        #expect(times(document.repeats) == [1.1, 1.6] && document.hasPatterns(document.lanes[0]))
    }
}

@MainActor @Test func patternsAreMadeFromOutside() async throws {
    try await withTrack { document in
        let remote = Remote(document)
        _ = try await remote("add_markers", ["markers": [["time": 0, "lane": "Bass"], ["time": 1, "lane": "Bass"]]])
        let made = try await remote(
            "add_patterns", ["patterns": [["time": 0, "lane": "Bass", "length": 2, "end": 6]]])
        guard case .array(let all) = made["patterns"], case .string(let id) = all[0]["id"] else {
            Issue.record("no pattern")
            return
        }
        #expect(document.lanes[0].isStack && document.repeats.count == 4)
        _ = try await remote(
            "add_patterns", ["patterns": [["time": 8, "lane": "Bass", "end": 9, "plays": .string(id)]]])
        #expect(times(document.repeats).last == 8)
        _ = try await remote("change_patterns", ["patterns": [["id": .string(id), "end": 4]]])
        #expect(document.repeats.count == 3)
        #expect(await remote.status("add_patterns", ["patterns": [["time": 0, "lane": "Bass", "end": 6]]]) == 400)
        #expect(
            await remote.status("add_patterns", ["patterns": [["time": 7, "lane": "Bass", "length": 1, "end": 6]]])
                == 400)
        _ = try await remote("remove_patterns", ["ids": [.string(id)]])
        #expect(document.patterns.all.isEmpty && document.markers.count == 2)
    }
}

@MainActor @Test func hitsAreCounted() async throws {
    try await withKicks { document in
        let first = document.markers[0].id
        document.repeatChosen()
        let cues = document.markers.compactMap { document.stackCues[$0.id] }
        #expect(cues.count == document.markers.count && cues.first?.on == 1)
        let numbers = cues.flatMap { [$0.on, $0.off].compactMap(\.self) }
        #expect(numbers == (1...numbers.count).map(Double.init), "each hit, then it going")
        let sheet = TrackSheet(document.track!, in: document.project, length: Ticks(seconds: 60)) { _ in nil }
        #expect(Set(sheet.lanes[0].stackCues.map(\.on)) == Set(cues.map(\.on)), "repeats have no more")
        #expect(document.stackCues[first] == sheet.lanes[0].stackCues[0])
    }
}
