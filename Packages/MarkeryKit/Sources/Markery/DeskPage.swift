import Foundation
import MarkeryFormats
import MarkeryModel

/// Which executor does what, on a page for a console's 15 faders with a key
/// under each, and two rows of encoders that press.
enum DeskPage {
    static let stems = 14

    static let controls: [GrandMA3.Control] = {
        func control(_ executor: Int, _ press: ControlAction) -> GrandMA3.Control {
            .init(executor, name(press), press: "/markery/\(press.path)")
        }
        func turn(
            _ executor: Int, _ name: String, _ left: ControlAction, _ right: ControlAction, press: ControlAction
        ) -> GrandMA3.Control {
            .init(
                executor, "Markery \(name)", press: "/markery/\(press.path)", left: "/markery/\(left.path)",
                right: "/markery/\(right.path)")
        }
        let keys: [ControlAction] = [
            .start, .toggle, .loop, .previousSection, .nextSection, .previousMarker, .nextMarker, .previousTrack,
            .nextTrack, .addSection, .addMarker, .lane(1), .lane(2), .lane(3), .lane(4),
        ]
        let level = stemLevels(201) {
            .init($0, "Markery Stem \($1) Level", press: "/markery/stem/\($1)/mute", isFader: true)
        }
        let solo = stemLevels(401) {
            .init(
                $0, "Markery Stem \($1)", press: "/markery/stem/\($1)/solo", left: "/markery/stem/\($1)/down",
                right: "/markery/stem/\($1)/up")
        }
        return keys.enumerated().map { control(101 + $0, $1) }
            + [.init(201, "Markery Main Level", press: "/markery/volume/mute", isFader: true)] + level
            + [
                turn(301, "Beats", .previousBeat, .nextBeat, press: .toggle),
                turn(302, "Bars", .previousBar, .nextBar, press: .start),
                turn(303, "Sections", .previousSection, .nextSection, press: .loop),
                turn(304, "Markers", .previousMarker, .nextMarker, press: .addMarker),
                turn(305, "Zoom", .zoomOut, .zoomIn, press: .zoomToFit),
            ] + (5...9).map { control(301 + $0, .lane($0)) }
            + [turn(401, "Main", .quieter, .louder, press: .muteMain)] + solo
    }()

    /// The macros they're named after that aren't added already.
    static let macros = controls.filter { !$0.isFader }.map { GrandMA3.Macro(name: $0.name, address: $0.press) }

    static func name(_ action: ControlAction) -> String { "Markery \(action.name)" }

    private static func stemLevels(
        _ first: Int, _ make: (_ executor: Int, _ stem: Int) -> GrandMA3.Control
    ) -> [GrandMA3.Control] { (1...stems).map { make(first + $0, $0) } }
}

/// A fader somewhere else that doesn't know where the one here is. It has no
/// effect until it gets to it, so nothing jumps.
struct CaughtFader {
    private var last: Double?
    private var left: Double?

    /// Whether the one here goes with it. `now` is where that is.
    mutating func moves(to place: Double, from now: Double) -> Bool {
        defer { last = place }
        let isHeld = left.map { abs($0 - now) < 0.005 } ?? false
        let passes = last.map { ($0 - now) * (place - now) <= 0 } ?? false
        guard isHeld || passes || abs(place - now) < 0.02 else {
            left = nil
            return false
        }
        left = place
        return true
    }
}
