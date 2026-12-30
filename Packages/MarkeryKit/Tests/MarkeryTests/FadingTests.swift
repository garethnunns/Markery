import AppKit
import MarkeryModel
import SwiftUI
import Testing

@testable import Markery

@MainActor @Test func fadesAreALanesOrAMarkers() async throws {
    try await withSong { document in
        document.addMarker(at: 0.1)
        document.addMarker(at: 0.3)
        let lane = document.lanes[0]
        document.setFades(Fades(fadeOut: Ticks(seconds: 0.05)), of: lane)
        #expect(document.fades(of: document.markers[0]).fadeOut == Ticks(seconds: 0.05))
        document.setFades(Fades(fadeOut: Ticks(seconds: 0.05)), of: document.lanes[0])
        #expect(document.undoLabel == "Change fades of Cues", "the same again isn't a change")
        document.chooseAllMarkers()
        document.setFades(Fades(fadeIn: Ticks(seconds: 0.02), isLinear: true))
        #expect(document.markers.allSatisfy { $0.item[.linear] == true && $0.item[.fadeOut] == nil })
        #expect(document.fades(of: document.markers[1]).fadeOut == Ticks(seconds: 0.05))
        document.undo()
        #expect(document.markers.allSatisfy { Fades($0.item) == Fades() })
        #expect(document.sheet?.lanes[0].fades.fadeOut == Ticks(seconds: 0.05))
    }
}

@MainActor @Test func aFadeCanBeDragged() async throws {
    try await withSong { document in
        let snaps = document.snaps
        document.snaps = false
        defer { document.snaps = snaps }
        document.addMarker(at: 0.1)
        document.setFades(Fades(fadeIn: Ticks(seconds: 0.05), fadeOut: Ticks(seconds: 0.05)))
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
