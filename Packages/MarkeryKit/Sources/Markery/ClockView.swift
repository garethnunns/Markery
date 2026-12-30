import AppKit
import SwiftUI

/// Where the playhead is, in the toolbar: bar and beat, time, then timecode. AppKit's, and
/// always the same size: as text in SwiftUI, each change laid out the whole
/// window again.
final class ClockView: NSView {
    static let size = NSSize(width: 292, height: 24)
    private let document: Document
    private var link: CADisplayLink?
    private var shown = ""

    init(_ document: Document) {
        self.document = document
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        toolTip = "Bar and beat, time, and timecode"
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { Self.size }

    /// The link keeps hold of this, so it goes when the window does.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        link?.add(to: .main, forMode: .common)
        refresh()
    }

    func refresh() {
        link?.isPaused = !document.transport.isPlaying
        tick()
    }

    private var parts: (bar: String, time: String, code: String) {
        let position = document.transport.position
        let bar = document.tempo.place(at: position).map { "\($0.bar).\($0.beat)" } ?? ""
        return (
            bar, "\(document.readout(at: position)) / \(document.readout(at: document.length, hasFrames: false))",
            document.timecode(at: position).description
        )
    }

    @objc private func tick() {
        let parts = parts
        guard "\(parts)" != shown else { return }
        shown = "\(parts)"
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor.labelColor,
        ]
        let (bar, time, code) = parts
        let y = (bounds.height - 16) / 2
        // The bar ends where the time starts, so neither moves the other.
        let width = (bar as NSString).size(withAttributes: attributes).width
        let middle = bar.isEmpty ? 24.0 : 64
        (bar as NSString).draw(at: NSPoint(x: middle - 12 - width, y: y), withAttributes: attributes)
        (time as NSString).draw(at: NSPoint(x: middle, y: y), withAttributes: attributes)
        let end = (code as NSString).size(withAttributes: attributes).width
        (code as NSString).draw(at: NSPoint(x: bounds.width - end, y: y), withAttributes: attributes)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { "\(parts.bar) \(parts.time) \(parts.code)" }
}

struct Clock: View {
    let document: Document

    var body: some View {
        let transport = document.transport
        // so it's put right when any of these change
        let _ = (transport.isPlaying, transport.position, document.tempo, document.length, document.project)
        Part(place: []) {
            ClockView(document)
        } update: {
            $0.refresh()
        }
    }
}
