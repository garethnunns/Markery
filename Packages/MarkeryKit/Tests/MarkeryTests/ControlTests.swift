import Foundation
import MarkeryEngine
import Testing

@testable import Markery
@testable import MarkeryModel

@MainActor @Test func buttonsWorkTheProject() async throws {
    let name = "markery-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try await withDocument { document, tracks in
        document.offer([tracks])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting || document.transport.isLoading }
        let controls = Controls(defaults)
        controls.front = { document }
        @MainActor func send(_ address: String, _ arguments: OSC.Argument...) {
            controls.hear(.osc(.init(address: address, arguments: arguments)))
        }

        // learnt, and moved to something else
        controls.learning = .nextTrack
        controls.hear(.midi("note 1 60"))
        #expect(controls.learning == nil && document.track?[.name] == "One", "learning it doesn't do it")
        controls.hear(.midi("note 1 60"))
        #expect(document.track?[.name] == "Three")
        controls.set("note 1 60", for: .previousTrack)
        #expect(controls.buttons == [.previousTrack: "note 1 60"] && Controls(defaults).buttons == controls.buttons)
        controls.hear(.midi("note 1 60"))
        controls.hear(.midi("note 1 60"))
        #expect(document.track?[.name] == "One", "and stays at the first")

        // a channel from a console, in the order they're patched
        #expect(
            ControlAction.allCases[5] == .nextTrack && ControlAction.allCases.count == 32
                && ControlAction.allCases[13] == .lane(1))
        controls.hear(.dmx(5))
        #expect(document.track?[.name] == "Three")
        controls.hear(.dmx(99))

        send("/markery/track", .int(3))
        #expect(document.track?[.name] == "Two")
        for wrong in [OSC.Argument.int(0), .int(4), .float(.nan), .float(1e30), .text("Nothing"), .bool(true)] {
            send("/markery/track", wrong)
            send("/markery/time", wrong)
        }
        #expect(document.track?[.name] == "Two")
        send("/markery/track", .text("One"))
        #expect(document.track?[.name] == "One")
        try await wait { document.transport.isLoading }

        // Main's level, however it's asked for
        do {
            // all in one go, as other tests use it too
            let routes = Routes.shared
            let was = (routes.level, routes.isMuted)
            defer { (routes.level, routes.isMuted) = was }
            send("/markery/volume/db", .int(-6))
            #expect(Fader.text(routes.level) == "-6.0")
            send("/markery/volume/up", .int(1))
            send("/markery/volume/up", .int(0))
            #expect(Fader.text(routes.level) == "-5.0")
            send("/markery/volume", .float(0))
            send("/markery/volume", .text("loud"))
            #expect(routes.level == 0)
            send("/markery/volume", .float(7))
            controls.hear(.dmx(24))
            #expect(Fader.text(routes.level) == "+5.0")
            send("/markery/volume/mute")
            #expect(routes.isMuted != was.1)
            controls.hear(.fader("control 1 7", 0.5))
            #expect(Fader.text(routes.level) == "+5.0", "not until it's learnt")
            controls.learnsFader = true
            controls.hear(.fader("control 1 7", 0.5))
            controls.hear(.fader("control 1 8", 0))
            #expect(!controls.learnsFader && abs(Fader.travel(for: routes.level) - 0.5) < 1e-9)
            #expect(Controls(defaults).fader == "control 1 7")
        }

        // a stem's level, which settles into one edit
        let stem = try #require(document.numberedStems.first)
        send("/markery/stem/1/up")
        send("/markery/stem/1/up")
        send("/markery/stem/1/up", .int(0))
        #expect(stem.gain == 1)
        try await wait { document.numberedStems[0].gain == 1 }
        #expect(Fader.text(document.numberedStems[0].gain) == "+2.0")
        document.undo()
        #expect(document.numberedStems[0].gain == 1)
        send("/markery/stem/1/mute")
        #expect(document.numberedStems[0].isMuted)
        send("/markery/stem/1/mute")
        send("/markery/stem/99/mute")
        #expect(!document.numberedStems[0].isMuted)

        // one on a console, by the sequence it's of, once it gets to where it is here
        controls.setDeskFaders([2144, 2145])
        @MainActor func slide(_ sequence: Int, _ level: Float) {
            controls.hear(
                .osc(
                    OSC.Message(
                        address: "/14.14.1.6.\(sequence)", arguments: [.text("FaderMaster"), .int(1), .float(level)])))
        }
        slide(2145, 10)
        slide(2145, 50)
        slide(9, 90)
        try await Task.sleep(for: .milliseconds(700))
        #expect(document.numberedStems[0].gain == 1, "not there yet")
        slide(2145, 95)
        slide(2145, 50)
        try await wait { document.numberedStems[0].gain == 1 }
        #expect(abs(Fader.travel(for: document.numberedStems[0].gain) - 0.5) < 0.001)

        // a second at a time, with no tempo
        send("/markery/beat/next")
        #expect(document.transport.position > 0)
        send("/markery/bar/previous")
        #expect(document.transport.position == 0)

        // sections, by number or name
        document.addSection(at: 0)
        document.addSection(at: 0.2)
        send("/markery/section", .float(2))
        #expect(document.transport.position == 0.2)
        send("/markery/section", .text("Section 1"))
        #expect(document.transport.position == 0)
        send("/markery/time", .float(0.25))
        #expect(document.transport.position == 0.25)

        // a marker for a press, and none as it's let go
        document.addLane()
        send("/markery/lane/1", .float(1))
        send("/markery/lane/1", .float(0))
        send("/markery/lane/9")
        #expect(document.markers.map(\.time.seconds) == [0.25])
        send("/markery/start")
        #expect(document.transport.position == 0)
        send("/elsewhere/lane/1")
        send("/markery/nonsense")
        #expect(document.markers.count == 1 && controls.last == "/markery/nonsense")
    }
}

@MainActor @Test func oscAddressesAreInTheHelp() throws {
    let docs = URL(filePath: #filePath).appending(path: "../../../../../docs/help.md").standardizedFileURL
    let text = try String(contentsOf: docs, encoding: .utf8)
    for action in ControlAction.allCases {
        if case .lane(let place) = action, (2...8).contains(place) { continue }
        #expect(text.contains("`/markery/\(action.path)`"), "\(action.path)")
    }
    #expect(Set(ControlAction.allCases.map(\.path)).count == ControlAction.allCases.count)
}

@Test func aConsoleFaderIsCaught() {
    var fader = CaughtFader()
    let moves = [(0.2, 0.9), (0.5, 0.9), (0.95, 0.9), (0.3, 0.95), (0.35, 0.8)]
    // not until it has gone past, then however far it goes, until the one here is moved
    #expect(moves.map { fader.moves(to: $0.0, from: $0.1) } == [false, false, true, true, false])
}

@Test func theConsolePageHasOneOfEach() {
    let controls = DeskPage.controls
    #expect(Set(controls.map(\.executor)).count == controls.count)
    #expect(controls.filter(\.isFader).map(\.executor).sorted() == Array(201...215))
    #expect(controls.allSatisfy { [1, 2, 3, 4].contains($0.executor / 100) && (1...15).contains($0.executor % 100) })
    // one name is one macro
    #expect(Set(DeskPage.macros.map(\.name)).count == DeskPage.macros.count)
    let paths = controls.flatMap { [$0.press, $0.left, $0.right].compactMap(\.self) }.filter { !$0.contains("/stem/") }
    #expect(paths.allSatisfy { path in ControlAction.allCases.contains { "/markery/\($0.path)" == path } })
}
