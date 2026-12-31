import AppKit
import MarkeryModel
import SwiftUI

/// What's coming, down the page from a line that marks now, and moving up to
/// it: a column for the sections and one for each lane.
final class WaterfallView: LiveView {
    var lanes = LiveLanes("waterfallLanes", hasHits: true) { didSet { if lanes != oldValue { needsDisplay = true } } }
    override var rate: Float { 60 }
    static let ahead = 2.0...60.0
    /// How many seconds there are below the line.
    private(set) var ahead = savedAhead
    static var savedAhead: Double { UserDefaults.standard.object(forKey: "waterfallSeconds") as? Double ?? 10 }
    /// As it was last zoomed, there or in another window.
    func useSavedZoom() { ahead = Self.savedAhead }
    private static let names = 22.0

    var line: Double { bounds.height * 0.2 }
    var perSecond: Double { max(1, bounds.height - Self.names - line) / ahead }
    func y(_ seconds: Double, at position: Double) -> Double { line + (seconds - position) * perSecond }

    /// The lanes that have something in for this track.
    var columns: [Lane] {
        let used = Set(document.markers.map(\.lane))
        return document.lanes.filter { used.contains($0.id) && lanes.has($0) }
    }

    /// The sections' first, then the lanes' in order.
    func frames(_ count: Int) -> (sections: CGRect, lanes: [CGRect]) {
        let height = bounds.height - Self.names
        let first = document.sections.isEmpty ? 0 : count == 0 ? bounds.width : min(150, bounds.width * 0.3)
        let each = count == 0 ? 0 : (bounds.width - first) / Double(count)
        return (
            CGRect(x: 0, y: 0, width: first, height: height),
            (0..<count).map { CGRect(x: first + Double($0) * each, y: 0, width: each, height: height) }
        )
    }

    override func draw(at position: Double) {
        guard bounds.height > 60 else { return }
        let columns = columns
        let frames = frames(columns.count)
        let (from, to) = (position - line / perSecond, position + ahead)

        let step = document.tempo.step(atLeast: 14 / perSecond)
        for beat in document.tempo.lines(from: from, to: to, step) {
            (beat.isBar ? NSColor.tertiaryLabelColor : NSColor.quaternaryLabelColor).setFill()
            CGRect(x: 0, y: y(beat.seconds, at: position), width: bounds.width, height: beat.isBar ? 1 : 0.5).fill()
        }

        for section in document.sections where section.range.upperBound > from && section.range.lowerBound < to {
            let (top, bottom) = (y(section.range.lowerBound, at: position), y(section.range.upperBound, at: position))
            let colour = NSColor(cgColor: .hex(section.colour)) ?? .gray
            let frame = frames.sections
            colour.withAlphaComponent(0.22).setFill()
            CGRect(x: frame.minX, y: top, width: frame.width, height: bottom - top).fill()
            colour.setFill()
            CGRect(x: 0, y: top - 1, width: bounds.width, height: 2).fill()
            // it's by the start, and waits at the line while the section's on
            let head = max(top, min(line, bottom - 24))
            Self.write(
                section.label, in: CGRect(x: frame.minX + 6, y: head + 2, width: frame.width - 12, height: 22),
                size: 14,
                weight: .semibold)
        }

        let places = Dictionary(zip(columns.map(\.id), zip(columns, frames.lanes))) { first, _ in first }
        for marker in document.played {
            let start = marker.time.seconds
            if start > to { break }
            guard start + max(marker.length, 0.3) > from, let (lane, frame) = places[marker.lane] else { continue }
            let top = y(start, at: position)
            let height = max(4, marker.length * perSecond - 1)
            let hasBeen = start + marker.length <= position
            let colour = (NSColor(cgColor: .hex(marker.colour ?? lane.colour)) ?? .gray)
                .withAlphaComponent(hasBeen ? 0.3 : 1)
            colour.setFill()
            NSBezierPath(
                roundedRect: CGRect(x: frame.minX + 3, y: top, width: frame.width - 6, height: height),
                xRadius: 2, yRadius: 2
            ).fill()
            guard !marker.label.isEmpty, frame.width > 40 else { continue }
            // in a long one it's by the start, and waits at the line while it's on
            let isInside = height >= 22
            let head = isInside ? max(top, min(line, top + height - 20)) + 2 : top + height + 1
            let words = CGRect(x: frame.minX + 7, y: head, width: frame.width - 14, height: 16)
            Self.write(
                marker.label, in: words, size: 12, weight: .medium,
                colour: hasBeen
                    ? .tertiaryLabelColor
                    : isInside ? Colours.isPale(marker.colour ?? lane.colour) ? .black : .white : .labelColor)
        }

        NSColor(cgColor: .hex(Colours.playhead))?.setFill()
        CGRect(x: 0, y: line - 1, width: bounds.width, height: 2).fill()

        NSColor.windowBackgroundColor.setFill()
        CGRect(x: 0, y: bounds.height - Self.names, width: bounds.width, height: Self.names).fill()
        for (lane, frame) in zip(columns, frames.lanes) {
            Self.write(
                lane.name,
                in: CGRect(
                    x: frame.minX + 4, y: bounds.height - Self.names, width: frame.width - 8, height: Self.names),
                size: 11, colour: .secondaryLabelColor, align: .center)
        }
        if columns.isEmpty, document.sections.isEmpty {
            Self.write(
                "This track's markers and sections show here.", in: bounds, size: 13, colour: .secondaryLabelColor,
                align: .center)
        }
    }

    /// Two fingers, or a pinch, for more or less at once.
    override func scrollWheel(with event: NSEvent) { zoom(exp(-event.scrollingDeltaY * 0.005)) }
    override func magnify(with event: NSEvent) { zoom(1 / (1 + event.magnification)) }

    func zoom(_ by: Double) {
        ahead = min(max(Self.ahead.lowerBound, ahead * by), Self.ahead.upperBound)
        UserDefaults.standard.set(ahead, forKey: "waterfallSeconds")
        needsDisplay = true
    }

    override func accessibilityValue() -> Any? { "\(Int(ahead)) seconds of what's coming" }
}

struct WaterfallPanel: View {
    let document: Document
    @State private var lanes = LiveLanes("waterfallLanes", hasHits: true)

    var body: some View {
        let transport = document.transport
        // so it's put right when any of these change
        let _ = (transport.isPlaying, transport.position, document.project, document.tempo, document.sections.count)
        Part(place: []) {
            WaterfallView(document)
        } update: {
            $0.lanes = lanes
            $0.refresh()
        }
        .overlay(alignment: .topTrailing) { LiveLanesMenu(document: document, lanes: $lanes) }
    }
}
