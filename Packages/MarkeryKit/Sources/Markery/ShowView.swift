import AppKit
import MarkeryModel
import SwiftUI

/// Where the track has got to, and what's next.
@MainActor struct Upcoming {
    struct Cue {
        let name: String
        let number: String
        let colour: String
        let seconds: Double
    }

    var section: TrackSection?
    var nextSection: TrackSection?
    /// How much of the section has gone, from 0 to 1.
    var gone = 0.0
    var cues: [Cue] = []

    /// Ones at the playhead have been.
    init(in document: Document, at position: Double, lanes: LiveLanes, count: Int = 4) {
        section = document.section(at: position)
        nextSection = document.sections.first { $0.time.seconds > position + 0.0005 }
        if let range = section?.range, range.upperBound > range.lowerBound {
            gone = min(max(0, (position - range.lowerBound) / (range.upperBound - range.lowerBound)), 1)
        }
        let shown = Dictionary(document.lanes.filter(lanes.has).map { ($0.id, $0) }) { first, _ in first }
        for marker in document.played where marker.time.seconds > position + 0.0005 {
            guard let lane = shown[marker.lane] else { continue }
            cues.append(
                Cue(
                    name: marker.name.isEmpty ? lane.name : marker.name, number: marker.item[.number] ?? "",
                    colour: marker.colour ?? lane.colour, seconds: marker.time.seconds))
            if cues.count == count { break }
        }
    }

    /// "1:05", or "4.2" for the last ten seconds. It gets to 0 as the cue does.
    static func countdown(_ seconds: Double) -> String {
        let left = max(0, seconds)
        if left < 9.95 { return String(format: "%.1f", left) }
        let whole = Int(left.rounded(.up))
        return whole < 60 ? "\(whole)" : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// The track, the section and the next cue, big enough to read from across a
/// room, however big it's made.
final class ShowFace: LiveView {
    var lanes = LiveLanes("showViewLanes", hasHits: false) { didSet { if lanes != oldValue { needsDisplay = true } } }

    override func draw(at position: Double) {
        let now = Upcoming(in: document, at: position, lanes: lanes)
        let edge = max(10, min(bounds.width, bounds.height) * 0.035)
        let all = bounds.insetBy(dx: edge, dy: edge)
        guard all.width > 60, all.height > 60 else { return }
        // as tall as they'd be in a window of the usual shape
        let unit = min(all.height, all.width * 0.8) / 100
        let quiet = NSColor.secondaryLabelColor
        var y = all.minY
        func row(_ height: Double) -> CGRect {
            defer { y += height * unit }
            return CGRect(x: all.minX, y: y, width: all.width, height: height * unit)
        }

        let top = row(9)
        let code = document.timecode(at: position).description
        let wide = Self.write(code, in: top, size: 7 * unit, weight: .medium, align: .right)
        Self.write(
            document.track?[.name] ?? "",
            in: CGRect(x: top.minX, y: top.minY, width: top.width - wide - edge, height: top.height),
            size: 7 * unit, weight: .medium, colour: quiet)

        y += 2 * unit
        let name = row(17)
        Self.write(now.section?.label ?? "", in: name, size: 14 * unit, weight: .bold)
        let bar = row(2)
        let round = NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2)
        NSColor.quaternaryLabelColor.setFill()
        round.fill()
        if let section = now.section, now.gone > 0 {
            NSGraphicsContext.saveGraphicsState()
            round.addClip()
            NSColor(cgColor: .hex(section.colour))?.setFill()
            CGRect(x: bar.minX, y: bar.minY, width: bar.width * now.gone, height: bar.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        y += 1.5 * unit
        if let next = now.nextSection {
            let line = row(8)
            let left = Upcoming.countdown(next.time.seconds - position)
            let wide = Self.write(left, in: line, size: 6 * unit, weight: .medium, align: .right)
            Self.write(
                next.label,
                in: CGRect(x: line.minX, y: line.minY, width: line.width - wide - edge, height: line.height),
                size: 6 * unit, colour: quiet)
        } else {
            _ = row(8)
        }

        y += 3 * unit
        if let cue = now.cues.first {
            // the rest of the height, but for the ones after
            let block = CGRect(x: all.minX, y: y, width: all.width, height: 34 * unit)
            NSColor(cgColor: .hex(cue.colour))?.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: block, xRadius: 2 * unit, yRadius: 2 * unit).fill()
            NSColor(cgColor: .hex(cue.colour))?.setFill()
            CGRect(x: block.minX, y: block.minY, width: 1.5 * unit, height: block.height).fill()
            let inside = block.insetBy(dx: 4 * unit, dy: 2 * unit)
            let count = CGRect(
                x: inside.maxX - inside.width * 0.42, y: inside.minY, width: inside.width * 0.42, height: inside.height)
            Self.write(
                Upcoming.countdown(cue.seconds - position), in: count, size: 24 * unit, weight: .bold, align: .right)
            let words = CGRect(x: inside.minX, y: inside.minY, width: inside.width * 0.56, height: inside.height)
            if cue.number.isEmpty {
                Self.write(cue.name, in: words, size: 14 * unit, weight: .semibold)
            } else {
                let (upper, lower) = words.divided(atDistance: words.height * 0.4, from: .minYEdge)
                Self.write(cue.number, in: upper, size: 9 * unit, weight: .medium, colour: quiet)
                Self.write(cue.name, in: lower, size: 14 * unit, weight: .semibold)
            }
            y = block.maxY + 1.5 * unit
        }
        for cue in now.cues.dropFirst() where y + 7 * unit <= all.maxY + 1 {
            let line = row(7)
            NSColor(cgColor: .hex(cue.colour))?.setFill()
            NSBezierPath(ovalIn: CGRect(x: line.minX, y: line.midY - unit, width: 2 * unit, height: 2 * unit)).fill()
            let wide = Self.write(
                Upcoming.countdown(cue.seconds - position), in: line, size: 5 * unit, colour: quiet, align: .right)
            Self.write(
                [cue.number, cue.name].filter { !$0.isEmpty }.joined(separator: "  "),
                in: CGRect(
                    x: line.minX + 4 * unit, y: line.minY, width: line.width - wide - edge - 4 * unit,
                    height: line.height),
                size: 5 * unit)
        }
    }

    override func accessibilityValue() -> Any? {
        let position = document.transport.position
        let now = Upcoming(in: document, at: position, lanes: lanes, count: 1)
        return [
            document.track?[.name], now.section?.label,
            now.cues.first.map { "\($0.name) in \(Upcoming.countdown($0.seconds - position))" },
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

struct ShowPanel: View {
    let document: Document
    @State private var lanes = LiveLanes("showViewLanes", hasHits: false)

    var body: some View {
        let transport = document.transport
        // so it's put right when any of these change
        let _ = (transport.isPlaying, transport.position, document.project, document.sections.count)
        Part(place: []) {
            ShowFace(document)
        } update: {
            $0.lanes = lanes
            $0.refresh()
        }
        .overlay(alignment: .bottomTrailing) { LiveLanesMenu(document: document, lanes: $lanes) }
    }
}
