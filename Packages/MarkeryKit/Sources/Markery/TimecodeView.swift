import AppKit
import MarkeryEngine
import MarkeryModel
import SwiftUI

/// Over a timecode stem's waveform: the timecode's offset, where it's first
/// read and again wherever it stops or jumps. In a show, where tracks have their
/// own, it's what the timecode is there.
final class TimecodeView: SeekingView, NSViewToolTipOwner {
    /// Nil until they've been read.
    private var runs: [TimecodeRun]?
    private var isShow = false

    func show(_ runs: [TimecodeRun]?, isShow: Bool) {
        (self.runs, self.isShow) = (runs, isShow)
        needsDisplay = true
        removeAllToolTips()
        for (_, place) in labels { addToolTip(place, owner: self, userData: nil) }
    }

    override func layout() {
        super.layout()
        show(runs, isShow: isShow)
    }

    private static let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.labelColor,
    ]

    private func text(_ run: TimecodeRun) -> String { isShow ? run.first.description : run.offsetText }

    /// The labels there's room for. One whose run started off to the left stays
    /// at the edge until the next gets there.
    private var labels: [(run: TimecodeRun, place: NSRect)] {
        guard let runs, bounds.width > 1 else { return [] }
        return runs.indices.compactMap { i in
            let run = runs[i]
            let next = i + 1 < runs.count ? view.x(runs[i + 1].start) : .infinity
            let x = view.x(run.start)
            guard next > 0, x < bounds.width else { return nil }
            let width = (text(run) as NSString).size(withAttributes: Self.attributes).width.rounded(.up) + 10
            let left = max(x, 0) + 3
            guard left + width + 2 <= next else { return nil }
            return (run, NSRect(x: left, y: (bounds.height - 16) / 2, width: width, height: 16))
        }
    }

    override func draw(_ dirty: NSRect) {
        guard let runs else { return }
        NSColor.labelColor.setFill()
        for run in runs {
            let x = view.x(run.start)
            if x >= -1, x <= bounds.width { NSRect(x: x, y: 2, width: 1, height: bounds.height - 4).fill() }
        }
        for (run, place) in labels { draw(text(run), in: place) }
        if runs.isEmpty {
            draw("No timecode found", in: NSRect(x: 3, y: (bounds.height - 16) / 2, width: 112, height: 16))
        }
    }

    private func draw(_ text: String, in place: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: place, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(in: place.insetBy(dx: 5, dy: 1.5), withAttributes: Self.attributes)
    }

    static func about(_ run: TimecodeRun) -> String {
        let fps = run.fps.formatted(.number.precision(.fractionLength(0...3)))
        // an edge can be found a hair before the second it's on
        let start = clock(run.start + 0.001, places: 1)
        return "Starts with \(run.first) at \(start), \(fps) fps\(run.first.rate.isDrop ? " drop" : "")"
    }

    func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?
    ) -> String { labels.first { $0.place.contains(point) }.map { Self.about($0.run) } ?? "" }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        labels.map { element("\(isShow ? "Timecode" : "Offset") \(text($0.run)). \(Self.about($0.run))", $0.place) }
    }
}

struct TimecodeOffsets: View {
    let document: Document
    let stem: Document.Stem

    var body: some View {
        let view = document.view
        let runs = document.timecodeRuns(of: stem)
        let isShow =
            document.isShow
            || document.track.map { document.project.show(of: document.version(of: $0)) != nil } == true
        Part(place: [view.start, view.perPoint, view.length]) {
            TimecodeView(document)
        } update: {
            $0.show(runs, isShow: isShow)
        }
        .task(id: "\(stem.source) \(stem.url?.path ?? "")") { await document.readTimecode(of: stem) }
    }
}
