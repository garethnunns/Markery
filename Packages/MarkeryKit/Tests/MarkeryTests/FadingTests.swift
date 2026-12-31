import AppKit
import MarkeryModel
import SwiftUI
import Testing

@testable import Markery

@MainActor @Test func fadesAreALanesOrAMarkers() async throws {
    try await withTrack { document in
        document.addMarker(at: 0.1)
        document.addMarker(at: 0.3)
        let lane = document.lanes[0]
        document.setFades(OwnFades(fadeOut: .time(Ticks(seconds: 0.05))), of: lane)
        #expect(document.fades(of: document.markers[0]).fadeOut == Ticks(seconds: 0.05))
        document.setFades(OwnFades(fadeOut: .time(Ticks(seconds: 0.05))), of: document.lanes[0])
        #expect(document.undoLabel == "Change fades of Cues", "the same again isn't a change")
        document.chooseAllMarkers()
        document.setFades(OwnFades(fadeIn: .time(Ticks(seconds: 0.02)), isLinear: true))
        #expect(document.markers.allSatisfy { $0.item[.linear] == true && $0.item[.fadeOut] == nil })
        #expect(document.fades(of: document.markers[1]).fadeOut == Ticks(seconds: 0.05))
        document.undo()
        #expect(document.markers.allSatisfy { OwnFades($0.item) == OwnFades() })
        #expect(document.sheet?.lanes[0].fades.fadeOut == Ticks(seconds: 0.05))
    }
}

@MainActor @Test func aFadeCanBeDragged() async throws {
    try await withTrack { document in
        let snaps = document.snaps
        document.snaps = false
        defer { document.snaps = snaps }
        document.addMarker(at: 0.1)
        document.setFades(OwnFades(fadeIn: .time(Ticks(seconds: 0.05)), fadeOut: .time(Ticks(seconds: 0.05))))
        let view = LanesView(document)
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 800, height: 60), styleMask: [], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        document.view.resize(800)
        @MainActor func event(_ kind: NSEvent.EventType, _ x: Double, _ y: Double) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: kind, location: view.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        @MainActor func drag(from: Double, to: Double, _ y: Double) throws {
            view.mouseDown(with: try event(.leftMouseDown, from, y))
            view.mouseDragged(with: try event(.leftMouseDragged, to, y))
            view.mouseUp(with: try event(.leftMouseUp, to, y))
        }
        let handles = try #require(view.handles(of: document.markers[0], document.fades(of: document.markers[0])))
        let (up, down) = (try #require(handles.in), try #require(handles.out))
        try drag(from: down, to: document.view.x(0.3), 23)
        let fades = document.fades(of: document.markers[0])
        #expect(abs(fades.fadeOut!.seconds - 0.15) < 0.002 && fades.fadeIn == Ticks(seconds: 0.05))
        try drag(from: up, to: document.view.x(0.05), 6)
        #expect(document.fades(of: document.markers[0]).fadeIn == Ticks(0), "not before the marker")
        #expect(document.markers[0].time == Ticks(seconds: 0.1), "and that stays where it is")
        window.contentView = nil
    }
}

@MainActor @Test func aFadeInBeatsGoesWithTheTempo() async throws {
    try await withTrack { document in
        document.addMarker(at: 0.1)
        document.setFades(OwnFades(fadeIn: .time(Ticks(seconds: 0.2)), fadeOut: .beats(0.5)), of: document.lanes[0])
        #expect(document.fades(of: document.markers[0]).fadeOut == Ticks(seconds: 0.25), "120 with no beat grid")
        let track = document.track!.id
        for (bpm, seconds) in [(60.0, 0.5), (150, 0.2)] {
            let there = document.project.all(.tempo, of: .track, track).first?.id
            let point = there.map { Change($0) } ?? Change(new: .tempo).setting(.track, track).setting(.time, Ticks(0))
            document.edit("Tempo", [point.setting(.bpm, bpm)])
            #expect(document.tempo.bpm(at: 0) == bpm)
            let fades = document.fades(of: document.markers[0])
            #expect(fades.fadeOut == Ticks(seconds: seconds) && fades.fadeIn == Ticks(seconds: 0.2))
            #expect(document.sheet?.lanes[0].fades == fades, "in the exports too")
        }
        // dragged, it's in beats, and as fine as there's room for
        let (snaps, time) = (document.snaps, Ticks(seconds: 0.45))
        defer { document.snaps = snaps }
        document.snaps = true
        #expect(document.fadeLength(time, at: Ticks(0), least: 0.02) == .beats(1.125))
        #expect(document.fadeLength(time, at: Ticks(0), least: 0.15) == .beats(1))
        #expect(document.fadeLength(Ticks(seconds: 0.41), at: Ticks(0), least: nil) == .beats(1.025))
        #expect(FadeLength(field: FadeLength.beats(0.5).field) == .beats(0.5))

        // later on, faster: the marker there says so in an export
        document.edit(
            "Faster",
            [Change(new: .tempo).setting(.track, track).setting(.time, Ticks(seconds: 0.2)).setting(.bpm, 300)])
        document.addMarker(at: 0.3)
        let sheet = try #require(document.sheet)
        #expect(sheet.lanes[0].fades.fadeOut == Ticks(seconds: 0.2))
        #expect(sheet.lanes[0].markers.map(\.fades.fadeOut) == [nil, Ticks(seconds: 0.1)])
    }
}
