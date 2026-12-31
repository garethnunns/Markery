import AppKit
import MarkeryModel
import SwiftUI

/// The markers of some lanes that are in sight, where they're shown: one that's
/// being dragged is where it's been dragged to.
@MainActor struct LaneMarkers {
    typealias Shown = (marker: Marker, x: Double, isChosen: Bool)
    /// For each lane, from left to right.
    private(set) var shown: [String: [Shown]] = [:]

    init(of lanes: [Lane], in document: Document, width: Double) {
        guard !lanes.isEmpty else { return }
        let here = Set(lanes.map(\.id))
        let view = document.view
        let moving = document.laneViews.allObjects.lazy.filter { $0.window != nil }.compactMap(\.moving).first
        for var marker in document.markers + document.repeats {
            // repeats are already where they're being dragged to
            let isChosen = !marker.isRepeat && document.chosenMarkers.contains(marker.id)
            if isChosen, let length = document.dragged?.length { marker.length = length.seconds }
            let lane = isChosen ? moving?.lane ?? marker.lane : marker.lane
            guard here.contains(lane) else { continue }
            let time = isChosen ? marker.time + (moving?.by ?? Ticks(0)) : marker.time
            let x = view.x(time.seconds)
            guard x + marker.length / view.perPoint > -400, x < width + 10 else { continue }
            shown[lane, default: []].append((marker, x, isChosen))
        }
        if moving != nil || !document.repeats.isEmpty { for lane in shown.keys { shown[lane]?.sort { $0.x < $1.x } } }
    }

    /// How strong a line is with this much room to the next. Close together
    /// they'd be a block of colour, and hide what they're over.
    static func strength(room: Double) -> Double { min(max(0, (room - 6) / 16), 1) }

    /// A faint line up from each of a lane's markers, to see which hit it's on.
    func drawLines(of lane: Lane, to bottom: Double, scale: Double, in context: CGContext) {
        guard let markers = shown[lane.id] else { return }
        // Chosen ones only make room for each other, so one being dragged among
        // a lot of others has its line.
        for isChosen in [false, true] {
            let places = markers.filter { $0.isChosen == isChosen }
            for (place, (marker, x, _)) in places.enumerated() where x > -1 {
                let before = place > 0 ? x - places[place - 1].x : .infinity
                let after = place + 1 < places.count ? places[place + 1].x - x : .infinity
                let strength = Self.strength(room: min(before, after)) * (isChosen ? 0.9 : 0.45)
                guard strength > 0.02 else { continue }
                context.setFillColor(CGColor.hex(marker.colour ?? lane.colour).copy(alpha: strength)!)
                // the same pixels as the line down its tab
                context.fill(CGRect(x: (x * scale).rounded() / scale - 0.5, y: 0, width: 1, height: bottom))
            }
        }
    }
}

/// The lines from the lanes under a waveform, over it.
final class LaneLinesView: TimelinePart {
    var place = Document.LanePlace.top

    override init(_ document: Document) {
        super.init(document)
        layer?.drawsAsynchronously = true
        document.lineViews.add(self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let lanes = document.lanes(at: place).filter { !$0.isCurve }
        let markers = LaneMarkers(of: lanes, in: document, width: bounds.width)
        for lane in lanes { markers.drawLines(of: lane, to: bounds.height, scale: scale, in: context) }
    }
}

struct LaneLines: View {
    let document: Document
    let place: Document.LanePlace

    var body: some View {
        let view = document.view
        // so it's drawn again when any of these change
        let _ = (document.markers.count, document.chosenMarkers, document.repeats.count)
        if !document.lanes(at: place).isEmpty {
            Part(place: [view.start, view.perPoint, view.length]) {
                LaneLinesView(document)
            } update: {
                $0.place = place
                $0.needsDisplay = true
            }
            .allowsHitTesting(false)
        }
    }
}
