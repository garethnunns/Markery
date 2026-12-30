import AppKit
import MarkeryModel
import SwiftUI

/// The playhead, and the ends of the loop, all the way down. While it plays it
/// moves them, and the timeline with them, for each frame the screen shows.
final class PlayheadView: NSView {
    private let document: Document
    private let playhead = CALayer()
    private let ends = [CALayer(), CALayer()]
    private var link: CADisplayLink?
    private var wasPlaying = false
    private var last = 0.0
    private var passing = Passing()

    /// Where the playhead is drawn, or nil when it's out of sight.
    var place: Double? { playhead.isHidden ? nil : playhead.frame.minX }

    init(_ document: Document) {
        self.document = document
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        for end in ends {
            end.backgroundColor = .hex(Colours.loop).copy(alpha: 0.7)
            layer?.addSublayer(end)
        }
        playhead.backgroundColor = .hex(Colours.playhead)
        layer?.addSublayer(playhead)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    /// The link keeps hold of this, so it goes when the window does.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(tick(_:)))
        // Drawing the timeline 120 times a second costs twice as much and looks
        // the same at the speed of a song.
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link?.add(to: .main, forMode: .common)
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    func refresh() {
        let isPlaying = document.transport.isPlaying
        if isPlaying, !wasPlaying { document.view.returnToPlayhead() }
        wasPlaying = isPlaying
        link?.isPaused = !isPlaying
        draw(at: document.transport.position)
    }

    @objc private func tick(_ link: CADisplayLink) { frame(at: link.timestamp) }

    func frame(at time: Double) {
        let transport = document.transport
        let position = transport.position
        // What's being dragged stays under the pointer.
        if transport.isPlaying, transport.scrub == nil, NSEvent.pressedMouseButtons == 0 {
            document.view.keepUp(with: position, after: min(max(0, time - last), 0.1))
        } else {
            document.view.stopFollowing()
        }
        last = time
        draw(at: position)
    }

    private func flash(at position: Double) {
        let transport = document.transport
        let isPlaying = transport.isPlaying && transport.scrub == nil
        let passed = passing.move(to: position, isPlaying: isPlaying, loop: transport.loop)
        guard !passed.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let markers = document.markers.filter { marker in
            passed.contains { $0.contains(marker.time.seconds) }
        }
        guard !markers.isEmpty else { return }
        for part in document.flashing.allObjects { (part as? Flashing)?.flash(markers) }
    }

    private func draw(at position: Double) {
        flash(at: position)
        document.showPlace(position)
        for part in document.flashing.allObjects { (part as? Flashing)?.follow(to: position) }
        let view = document.view
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let loop = document.transport.loop
        for (end, seconds) in zip(ends, [loop?.lowerBound, loop?.upperBound]) {
            end.isHidden = seconds == nil
            if let seconds { end.frame = CGRect(x: view.x(seconds) - 0.5, y: 0, width: 1, height: bounds.height) }
        }
        let x = view.x(position)
        playhead.isHidden = x < 0 || x > bounds.width
        playhead.frame = CGRect(x: min(x, bounds.width - 1.5), y: 0, width: 1.5, height: bounds.height)
    }
}

struct Playhead: View {
    let document: Document

    var body: some View {
        let view = document.view
        let transport = document.transport
        // so it's put right when any of these change
        let _ = (transport.loop, transport.isPlaying, transport.position)
        Part(place: [view.start, view.perPoint, view.length]) {
            PlayheadView(document)
        } update: {
            $0.refresh()
        }
        .allowsHitTesting(false)
    }
}
