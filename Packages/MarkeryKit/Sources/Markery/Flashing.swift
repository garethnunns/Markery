import AppKit
import MarkeryModel
import SwiftUI

/// Works out what the playhead has gone past since it was last asked.
struct Passing {
    private var last: Double?
    private var wasPlaying = false
    /// Further than this in one go is a jump, and not playing.
    private static let most = 0.5
    /// It may have moved on a little before it's first asked.
    private static let slack = 0.02

    mutating func move(to now: Double, isPlaying: Bool, loop: Range<Double>?) -> [ClosedRange<Double>] {
        defer { (last, wasPlaying) = (now, isPlaying) }
        guard isPlaying else { return [] }
        let started = [now - Self.slack...now]
        guard let last else { return started }
        if now >= last, now - last <= Self.most {
            // from exactly where it was, if that's where it started
            return [(wasPlaying ? last.nextUp : last)...max(now, last.nextUp)]
        }
        if let loop, wasPlaying, now < last, last <= loop.upperBound, loop.upperBound - last <= Self.most,
            now >= loop.lowerBound, now - loop.lowerBound <= Self.most
        {
            // the end of the loop isn't in it, so a marker there isn't heard
            return [last.nextUp...max(last.nextUp, loop.upperBound.nextDown), loop.lowerBound...now]
        }
        return started
    }
}

/// Something that lights up for a moment as the playhead passes a marker.
@MainActor protocol Flashing: AnyObject {
    func flash(_ markers: [Marker])
    /// Where the playhead is, for each frame.
    func follow(to seconds: Double)
}

extension Flashing {
    func follow(to seconds: Double) {}
}

/// Layers that light up and fade, leaving what's under them alone, so nothing
/// is drawn again for it.
@MainActor struct Flashes {
    static let length = 0.5
    private var lit: [(layer: CALayer, time: Ticks, until: Double)] = []
    var count: Int { lit.count }

    mutating func add(_ place: CGRect, _ colour: String, strength: Double, to layer: CALayer, at time: Ticks = Ticks(0))
    {
        let now = CACurrentMediaTime()
        // The oldest go early if there are a great many at once.
        while let first = lit.first, first.until <= now || lit.count >= 100 {
            first.layer.removeFromSuperlayer()
            lit.removeFirst()
        }
        let flash = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flash.frame = place
        flash.cornerRadius = 3
        flash.backgroundColor = CGColor.hex(colour).copy(alpha: strength)
        flash.opacity = 0
        layer.addSublayer(flash)
        CATransaction.commit()
        let fade = CABasicAnimation(keyPath: "opacity")
        (fade.fromValue, fade.toValue, fade.duration) = (1, 0, Self.length)
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        flash.add(fade, forKey: "fade")
        lit.append((flash, time, now + Self.length))
    }

    /// Moves them across to where their markers are now.
    func move(_ x: (Ticks) -> Double) {
        guard !lit.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for flash in lit { flash.layer.frame.origin.x = x(flash.time) }
        CATransaction.commit()
    }
}

/// Behind a lane's name, to light it up.
struct LaneFlash: NSViewRepresentable {
    let document: Document
    let lane: String
    let colour: String

    func makeNSView(context: Context) -> LaneFlashView { LaneFlashView(document) }
    func updateNSView(_ view: LaneFlashView, context: Context) { (view.lane, view.colour) = (lane, colour) }
}

final class LaneFlashView: NSView, Flashing {
    var lane = ""
    var colour = Colours.plain
    private var flashes = Flashes()

    init(_ document: Document) {
        super.init(frame: .zero)
        wantsLayer = true
        document.flashing.add(self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func flash(_ markers: [Marker]) {
        guard let layer, let marker = markers.first(where: { $0.lane == lane }) else { return }
        flashes.add(bounds, marker.colour ?? colour, strength: 0.3, to: layer)
    }
}
