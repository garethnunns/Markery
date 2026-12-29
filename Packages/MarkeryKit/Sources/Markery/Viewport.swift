import Foundation
import Observation

/// Which part of a song a timeline shows, in seconds.
@MainActor @Observable final class Viewport {
    /// The left edge.
    private(set) var start = 0.0
    /// How much of the song is in a point across, once it has been zoomed.
    /// Until then all of the song fits.
    private var zoomed: Double?
    private(set) var width = 1.0
    var length = 0.0 { didSet { if length != oldValue { settle() } } }
    @ObservationIgnored private var heard = 0.0

    /// As far in as it goes: 1,500 points a second.
    private static let closest = 1.0 / 1_500

    private var fitting: Double { max(length, 0.001) / width }
    var perPoint: Double { zoomed ?? fitting }
    var span: Double { perPoint * width }
    var isZoomed: Bool { zoomed != nil }

    func x(_ seconds: Double) -> Double { (seconds - start) / perPoint }
    func seconds(_ x: Double) -> Double { start + x * perPoint }

    func resize(_ width: Double) {
        guard width > 0, width != self.width else { return }
        self.width = width
        settle()
    }

    func fit() {
        zoomed = nil
        start = 0
    }

    /// Zooms in, or out for less than 1, with what's at `x` staying there.
    func zoom(_ by: Double, at x: Double) {
        guard by > 0, by.isFinite, length > 0 else { return }
        let held = seconds(x)
        let wanted = perPoint / by
        guard wanted < fitting else { return fit() }
        zoomed = max(wanted, min(Self.closest, fitting))
        start = held - x * perPoint
        settle()
    }

    /// Zooms with the playhead staying where it is, or the middle if it's out
    /// of sight.
    func zoom(_ by: Double) {
        let place = x(heard)
        zoom(by, at: (0...width).contains(place) ? place : width / 2)
    }

    func scroll(_ points: Double) {
        start += points * perPoint
        settle()
    }

    func scroll(to seconds: Double) {
        start = seconds
        settle()
    }

    /// Keeps up with the playhead, a page at a time, unless somebody has
    /// scrolled away from it to look at something else.
    func follow(_ seconds: Double) {
        let wasSeen = (start...(start + span)).contains(heard)
        let jumped = abs(seconds - heard) > 1
        heard = seconds
        guard wasSeen || jumped, !(start...(start + span)).contains(seconds) else { return }
        start = seconds - span * 0.05
        settle()
    }

    private func settle() {
        if let zoomed, zoomed >= fitting { self.zoomed = nil }
        start = min(max(0, start), max(0, length - span))
    }
}
