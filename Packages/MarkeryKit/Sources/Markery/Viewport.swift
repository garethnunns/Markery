import AppKit
import Observation

/// Which part of a song a timeline shows, in seconds.
@MainActor @Observable final class Viewport {
    /// The left edge.
    var start: Double { place + pull * perPoint }
    /// The same, but for being pulled past an end.
    private var place = 0.0
    /// How far it has been pulled past the start, below 0, or the end, in
    /// points.
    private(set) var pull = 0.0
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
        place = 0
        pull = 0
        grab()
    }

    /// Zooms in, or out for less than 1, with what's at `x` staying there.
    func zoom(_ by: Double, at x: Double) {
        guard by > 0, by.isFinite, length > 0 else { return }
        let held = seconds(x)
        let wanted = perPoint / by
        guard wanted < fitting else { return fit() }
        zoomed = max(wanted, min(Self.closest, fitting))
        place = held - x * perPoint
        settle()
    }

    /// Zooms with the playhead staying where it is, or the middle if it's out
    /// of sight.
    func zoom(_ by: Double) {
        let place = x(heard)
        zoom(by, at: (0...width).contains(place) ? place : width / 2)
    }

    private var last: Double { max(0, length - span) }

    func scroll(_ points: Double) {
        place += points * perPoint
        settle()
    }

    func scroll(to seconds: Double) {
        place = seconds
        settle()
    }

    /// Keeps up with the playhead, a page at a time, unless somebody has
    /// scrolled away from it to look at something else.
    func follow(_ seconds: Double) {
        let wasSeen = (start...(start + span)).contains(heard)
        let jumped = abs(seconds - heard) > 1
        heard = seconds
        guard wasSeen || jumped, !(start...(start + span)).contains(seconds) else { return }
        place = seconds - span * 0.05
        settle()
    }

    private func settle() {
        if let zoomed, zoomed >= fitting { self.zoomed = nil }
        place = min(max(0, place), last)
    }

    // MARK: Rubber banding

    /// How far the fingers have gone past an end: it follows them less and less.
    @ObservationIgnored private var reach = 0.0
    @ObservationIgnored private var spring: Timer?
    @ObservationIgnored private var bounce = (from: 0.0, speed: 0.0)
    /// A flick keeps sending events after it has bounced. They're not another.
    @ObservationIgnored private var hasBounced = false

    /// Fingers are on it: it stops where it is, even part way back.
    func grab() {
        hasBounced = false
        spring?.invalidate()
        spring = nil
        reach = Self.reach(for: pull, across: width)
    }

    /// Moves with the fingers.
    func drag(_ points: Double) {
        guard isZoomed, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return scroll(points) }
        var points = points
        // Back from past an end first, and only then along.
        if reach != 0 {
            let back = reach + points
            if back.sign == reach.sign {
                (reach, points) = (back, 0)
            } else {
                (reach, points) = (0, back)
            }
        }
        let wanted = place + points * perPoint
        place = min(max(0, wanted), last)
        reach += (wanted - place) / perPoint
        pull = Self.pull(for: reach, across: width)
    }

    func release() { if pull != 0 { springBack(at: 0) } }

    /// Carries on after a flick. It bounces off an end with the speed it had.
    func coast(_ points: Double, over seconds: Double) {
        guard !hasBounced else { return }
        let wanted = place + points * perPoint
        scroll(points)
        guard isZoomed, abs(wanted - place) > perPoint / 2,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else { return }
        springBack(at: points / min(max(seconds, 1.0 / 120), 1.0 / 30))
    }

    /// Goes back from where it is and with the speed it has, in points a second.
    private func springBack(at speed: Double) {
        spring?.invalidate()
        hasBounced = true
        bounce = (pull, speed)
        let began = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [self] _ in
            MainActor.assumeIsolated { step(CACurrentMediaTime() - began) }
        }
        RunLoop.main.add(timer, forMode: .common)
        spring = timer
    }

    /// Where the spring has got to after a time: it settles without swinging
    /// past.
    func step(_ time: Double) {
        guard spring != nil else { return }
        let stiffness = 2 * Double.pi / 0.4
        pull = (bounce.from + (bounce.speed + stiffness * bounce.from) * time) * exp(-stiffness * time)
        if time > 0.7 {
            pull = 0
            spring?.invalidate()
            spring = nil
        }
    }

    /// The way the Mac's own scrolling gives: never more than the width.
    private static func pull(for reach: Double, across width: Double) -> Double {
        let far = (1 - 1 / (abs(reach) * 0.55 / width + 1)) * width
        return reach < 0 ? -far : far
    }

    private static func reach(for pull: Double, across width: Double) -> Double {
        let far = min(abs(pull), width * 0.99)
        let reach = (1 / (1 - far / width) - 1) * width / 0.55
        return pull < 0 ? -reach : reach
    }
}
