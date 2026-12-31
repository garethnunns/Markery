import AppKit
import MarkeryModel
import MarkeryRemote
import SwiftUI
import Testing

@testable import Markery

private func near(_ a: Double?, _ b: Double, within: Double = 0.01) -> Bool { a.map { abs($0 - b) < within } ?? false }

@MainActor @Test func aCurveIsMadeOfPoints() async throws {
    try await withTrack { document in
        document.addCurveLane()
        let lane = try #require(document.lanes.first)
        #expect(lane.isCurve && document.chosenLane == lane.id && document.markerLanes.isEmpty)
        // M adds a point there, not a marker
        document.addMarker(at: 0.1)
        #expect(document.markers.isEmpty && document.curves[lane.id]?.count == 1)
        document.addPoint(at: Ticks(seconds: 0.3), value: 1, in: lane.id)
        document.addPoint(at: Ticks(seconds: 0.2), in: lane.id)
        let dots = try #require(document.curves[lane.id])
        #expect(dots.count == 3 && dots.map(\.point.time) == [0.1, 0.2, 0.3].map { Ticks(seconds: $0) })
        #expect(document.undoLabel == "Add point" && document.chosenPoints == [dots[1].id])
        #expect(dots[0].point.handleOut != nil && dots[2].point.handleIn != nil, "each goes towards the next")
        document.removePoints()
        #expect(document.curves[lane.id]?.count == 2)
        document.undo()
        #expect(document.curves[lane.id] == dots)
        // it can't pass the next
        #expect(document.limit(Ticks(seconds: 5), of: [dots[1].id], in: dots) < Ticks(seconds: 0.1))
        document.chosenPoints = Set(dots.map(\.id))
        document.bend(.straight)
        #expect(document.curves[lane.id]!.allSatisfy { $0.point.handleIn == nil && $0.point.handleOut == nil })
        #expect(document.sheet?.lanes[0].curve.points.count == 3)
        // what holds markers can't become one
        document.addLane()
        let other = try #require(document.markerLanes.first)
        document.addMarker(at: 0.1, in: other.id)
        document.setCurve(other)
        #expect(document.lanes.count { $0.isCurve } == 1)
    }
}

@MainActor @Test func pointsAndHandlesAreDragged() async throws {
    try await withTrack { document in
        let snaps = document.snaps
        document.snaps = false
        defer { document.snaps = snaps }
        document.addCurveLane()
        let lane = document.lanes[0]
        for (time, value) in [(0.1, 0.2), (0.2, 0.8), (0.4, 0.4)] {
            document.addPoint(at: Ticks(seconds: time), value: value, in: lane.id)
        }
        let view = CurveView(document)
        view.lane = lane
        view.frame = NSRect(x: 0, y: 0, width: 800, height: CurveView.height)
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 800, height: CurveView.height), styleMask: [],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil }
        document.view.resize(800)
        @MainActor func event(_ kind: NSEvent.EventType, _ at: NSPoint, _ clicks: Int = 1) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: kind, location: view.convert(at, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        @MainActor func drag(_ from: NSPoint, _ to: NSPoint) throws {
            view.mouseDown(with: try event(.leftMouseDown, from))
            view.mouseDragged(with: try event(.leftMouseDragged, to))
            view.mouseUp(with: try event(.leftMouseUp, to))
        }
        @MainActor func place(_ time: Double, _ value: Double) -> NSPoint {
            NSPoint(x: document.view.x(time), y: view.y(value))
        }
        document.chosenPoints = []
        try drag(place(0.2, 0.8), place(0.3, 0.5))
        var middle = try #require(document.curves[lane.id]?[1].point)
        #expect(near(middle.time.seconds, 0.3, within: 0.002) && near(middle.value, 0.5))
        #expect(document.undoLabel == "Move point")
        let handle = try #require(middle.handleOut)
        try drag(place((middle.time + handle.time).seconds, middle.value + handle.value), place(0.35, 0.7))
        middle = try #require(document.curves[lane.id]?[1].point)
        #expect(near(middle.handleOut?.value, 0.2) && near(middle.handleOut?.time.seconds, 0.05, within: 0.002))
        #expect((middle.handleIn?.value ?? 0) < 0, "the other turns with it")
        // a double click adds one
        let place = place(0.05, 0.9)
        view.mouseDown(with: try event(.leftMouseDown, place, 2))
        view.mouseUp(with: try event(.leftMouseUp, place, 2))
        #expect(near(document.curves[lane.id]?.first?.point.value, 0.9))
    }
}

@MainActor @Test func aCurveIsSentAsItChanges() async throws {
    try await withTrack { document in
        document.addCurveLane()
        let lane = document.lanes[0]
        document.addPoint(at: Ticks(0), value: 0, in: lane.id)
        document.addPoint(at: Ticks(seconds: 0.25), value: 1, in: lane.id)
        #expect(document.timedCues.isEmpty)
        document.setSends([lane.id: "control 1 7 {value}"], sections: "")
        let cues = document.timedCues
        #expect(cues.first?.message == .control(channel: 0, controller: 7, value: 0))
        #expect(cues.contains { $0.message == .control(channel: 0, controller: 7, value: 127) })
        let gaps = zip(cues, cues.dropFirst()).map { $1.seconds - $0.seconds }
        #expect(gaps.allSatisfy { $0 > 0.024 && $0 < 0.251 }, "often as it changes, and now and then after")
        #expect(document.transport.cues == cues)
        document.setSends([lane.id: "control 1 7 100"], sections: "")
        #expect(document.timedCues.isEmpty, "there's no curve in that")
    }
}

/// With a stem that has something in it.
@MainActor private func withKick(_ body: @MainActor (Markery.Document) async throws -> Void) async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        try thumps(tracks.appending(path: "One/Kick.wav"), seconds: 5)
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        try await body(document)
    }
}

@MainActor @Test func aStemIsFollowed() async throws {
    try await withKick { document in
        let (mix, detail) = (
            UserDefaults.standard.object(forKey: "curveMix"), UserDefaults.standard.object(forKey: "curveDetail")
        )
        defer {
            UserDefaults.standard.set(mix, forKey: "curveMix")
            UserDefaults.standard.set(detail, forKey: "curveDetail")
        }
        let stem = try #require(document.stems.first { $0.name == "Kick" })
        document.findCurve(in: stem)
        try await wait { document.finding?.isLooking == true }
        let finding = try #require(document.finding)
        #expect(finding.problem == nil && !finding.curve.isEmpty && document.curves.isEmpty)
        document.useFinding()
        let lane = try #require(document.lanes.first)
        #expect(lane.isCurve && lane.name == "\(stem.name) Curve" && document.curves[lane.id]?.isEmpty == false)
        #expect(document.undoLabel == "Follow \(stem.name)")
        // again, it's the same lane
        document.findCurve(in: stem)
        try await wait { document.finding?.isLooking == true }
        #expect(document.finding?.lane == lane.id)
        document.useFinding()
        #expect(document.lanes.count == 1)
    }
}

@MainActor @Test func curvesOverTheAPI() async throws {
    try await withKick { document in
        let remote = Remote(document)
        let made = try await remote(
            "set_curve",
            [
                "lane": "Fader", "smooth": true,
                "points": [
                    ["time": 0, "value": 0], ["time": 0.2, "value": 60], ["time": 0.4, "value": 100],
                ],
            ])
        let lane = try #require(document.lanes.first)
        #expect(lane.isCurve && lane.name == "Fader" && document.curves[lane.id]?.count == 3)
        #expect(document.curves[lane.id]![1].point.handleIn != nil)
        #expect(try await remote("get_curves", as: .read) == ["curves": [made]])
        _ = try await remote("set_curve", ["lane": "fader", "points": [["time": 0.1, "value": 50]]])
        #expect(document.lanes.count == 1 && document.curves[lane.id]?.map(\.point.value) == [0.5])
        await #expect(throws: WebProblem.self) {
            try await remote("add_markers", ["markers": [["time": 0, "lane": "Fader"]]])
        }
        await #expect(throws: WebProblem.self) {
            try await remote("set_curve", ["lane": "Fader", "points": [["time": 0, "value": 101]]])
        }
        let stem = try #require(document.stems.first { $0.name == "Kick" })
        _ = try await remote("follow_stem", ["id": .string(stem.id), "pitch": 0])
        #expect(document.lanes.count == 2)
        _ = try await remote("follow_stem", ["id": .string(stem.id), "lane": "Fader"])
        #expect(document.lanes.count == 2 && document.undoLabel == "Follow \(stem.name)")
        _ = try await remote("add_markers", ["markers": [["time": 0, "lane": "Cues"]]])
        await #expect(throws: WebProblem.self) { try await remote("set_curve", ["lane": "Cues", "points": []]) }
    }
}
