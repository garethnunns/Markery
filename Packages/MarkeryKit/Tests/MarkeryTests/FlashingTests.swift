import AppKit
import MarkeryModel
import Testing

@testable import Markery

@Test func whatThePlayheadPasses() {
    var passing = Passing()
    func passed(_ time: Double, _ now: Double, isPlaying: Bool = true, loop: Range<Double>? = nil) -> Bool {
        passing.move(to: now, isPlaying: isPlaying, loop: loop).contains { $0.contains(time) }
    }
    #expect(!passed(1, 1, isPlaying: false))
    // one that's exactly where it starts from counts, once
    #expect(passed(1, 1.01))
    #expect(!passed(1, 1.03))
    #expect(!passed(1.03, 1.05))
    #expect(passed(1.07, 1.07))
    #expect(!passed(1.07, 1.07))
    // jumping passes nothing on the way
    #expect(!passed(3, 5))
    #expect(!passed(3, 2))
    // round a loop, its start is passed and its end isn't
    #expect(!passed(9, 3.95, loop: 2..<4))
    var again = passing
    var ranges = again.move(to: 2.01, isPlaying: true, loop: 2..<4)
    #expect(ranges.contains { $0.contains(2) })
    #expect(ranges.contains { $0.contains(3.97) })
    #expect(!ranges.contains { $0.contains(4) })
    again = passing
    ranges = again.move(to: 2.01, isPlaying: true, loop: nil)
    #expect(!ranges.contains { $0.contains(3.97) })
    // stopping passes nothing
    #expect(!passed(3.96, 3.97, isPlaying: false))
}

@MainActor @Test func linesGoUpToTheWaveform() async throws {
    #expect(LaneMarkers.strength(room: 5) == 0)
    #expect(LaneMarkers.strength(room: 14) == 0.5)
    #expect(LaneMarkers.strength(room: .infinity) == 1)
    try await withTrack { document in
        document.addLane()
        document.addLane()
        document.view.resize(500)
        let lane = document.lanes[1]
        for time in [0.1, 0.3, 0.302] { document.addMarker(at: time, in: lane.id) }
        document.chosenMarkers = []
        @MainActor func strengths(_ places: [Int]) throws -> [Double] {
            let context = try #require(
                CGContext(
                    data: nil, width: 500, height: 4, bitsPerComponent: 8, bytesPerRow: 2_000,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setShouldAntialias(false)
            LaneMarkers(of: document.lanes, in: document, width: 500)
                .drawLines(of: lane, to: 4, scale: 2, in: context)
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return places.map { place in
                (place - 1...place + 1).map { Double(bytes[$0 * 4 + 3]) / 255 }.max()!
            }
        }
        // on its own, and two that are too close
        var found = try strengths([100, 200, 300])
        #expect(abs(found[0] - 0.45) < 0.02)
        #expect(found[1] == 0)
        #expect(found[2] == 0)
        // one that's chosen stands out from those beside it
        document.chosenMarkers = [document.markers[1].id]
        found = try strengths([100, 300])
        #expect(found[1] > 0.8)
    }
}

@MainActor @Test func passingAMarkerLightsItsLane() async throws {
    try await withTrack { document in
        document.addLane()
        document.addLane()
        document.view.resize(500)
        for lane in document.lanes { document.addMarker(at: 0.1, in: lane.id) }
        let all = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 200))
        all.wantsLayer = true
        let window = NSWindow(contentRect: all.frame, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = all
        let lanes = LanesView(document)
        lanes.frame = NSRect(x: 0, y: 0, width: 500, height: 60)
        let name = LaneFlashView(document)
        name.frame = NSRect(x: 0, y: 100, width: 100, height: 30)
        name.lane = document.lanes[1].id
        all.addSubview(lanes)
        all.addSubview(name)
        @MainActor func lit(_ view: NSView) -> Int {
            view.layer?.sublayers?.count { $0.animation(forKey: "fade") != nil } ?? 0
        }
        let first = document.markers.filter { $0.lane == document.lanes[0].id }
        name.flash(first)
        #expect(lit(name) == 0)
        name.flash(document.markers)
        #expect(lit(name) == 1)
        lanes.flash(document.markers)
        #expect(lit(lanes) == 2)
        // it stays on its marker as the track moves under it
        let flash = try #require(lanes.layer?.sublayers?.first { $0.animation(forKey: "fade") != nil })
        #expect(abs(flash.frame.minX - 92) < 0.01)
        document.view.zoom(2)
        lanes.refresh()
        #expect(abs(flash.frame.minX - (document.view.x(0.1) - 8)) < 0.01)
    }
}
