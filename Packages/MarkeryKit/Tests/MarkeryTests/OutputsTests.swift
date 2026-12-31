import Foundation
import MarkeryEngine
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func outputsAreRememberedForEachDevice() throws {
    let name = "markery-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let outputs = Outputs(defaults)
    var setup = OutputSetup()
    (setup.name, setup.delay, setup.source, setup.bands[1].gain) = ("Delays", 12.5, 0, -4)
    outputs["Interface", 1] = setup
    #expect(Outputs(defaults)["Interface", 1] == setup)
    #expect(Outputs(defaults)["Interface", 0] == OutputSetup() && Outputs(defaults)["Other", 1] == OutputSetup())

    // one saved by a version that knew less, or more
    let old = Data(#"{"Interface": {"0": {"name": "PA", "level": 0.5, "new": 1, "bands": []}}}"#.utf8)
    defaults.set(old, forKey: "outputs")
    let read = Outputs(defaults)["Interface", 0]
    #expect(read.name == "PA" && read.level == 0.5 && read.bands == OutputSetup.flat)
}

@MainActor @Test func severalDevicesAreOneRowOfOutputs() {
    let main = AudioDevice(id: 1, name: "Interface", outputs: 8)
    let odd = AudioDevice(id: 2, name: "One Out", outputs: 1)
    let two = AudioDevice(id: 3, name: "Laptop", outputs: 2)
    let rig = Rig(main: main, others: [odd, two, main])
    #expect(rig.devices.map(\.name) == ["Interface", "Laptop", "One Out"] && rig.outputs == 11)
    #expect(rig.output(7, of: nil) == 7 && rig.output(8, of: nil) == nil && rig.output(7, of: "Interface") == 7)
    #expect(rig.output(1, of: "Laptop") == 9 && rig.output(0, of: "One Out") == 10)
    #expect(rig.output(1, of: "One Out") == nil && rig.output(0, of: "Gone") == nil)
    // what Main plays on goes last if it has to, and is still Main
    let small = Rig(main: odd, others: [main])
    #expect(small.devices.first == main && small.output(0, of: nil) == 8 && small.output(1, of: nil) == nil)
}

@MainActor @Test func routesAreRememberedAndDrumsGoTogether() throws {
    let name = "markery-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let routes = Routes(defaults)
    #expect(routes.level == 1 && routes.route(for: "kick") == nil && routes.pair(on: "Interface") == 0)
    routes.stems["drums"] = .init(device: "Interface", pair: 1, level: 0.5)
    routes.stems["snare"] = .init(pair: 2, isMuted: true)
    routes.setPair(3, on: "Interface")
    routes.level = 0.25
    let again = Routes(defaults)
    #expect(again.route(for: "kick")?.pair == 1 && again.route(for: "snare")?.gain == 0)
    #expect(again.route(for: "bass") == nil && again.route(for: nil) == nil && again.route(for: "main") == nil)
    #expect(again.level == 0.25 && again.pair(on: "Interface") == 3 && again.pair(on: "Laptop") == 0)
    for _ in 0..<40 { again.turn(by: 1) }
    #expect(again.level == Fader.gain(at: 1))
    again.level = 0
    again.turn(by: 1)
    #expect(again.level > 0, "it comes back up")
}

@MainActor @Test func volumeAndRoutesAreSetFromOutside() async throws {
    try await withDocument { document, _ in
        guard let device = document.transport.device else { return }  // GitHub's Macs may have none
        let routes = Routes.shared
        let was = (routes.level, routes.isMuted, routes.stems)
        defer { (routes.level, routes.isMuted, routes.stems) = was }
        let remote = Remote(document)
        let set = try await remote("set_volume", ["db": -6, "muted": true], as: .control)
        #expect(abs(routes.level - 0.501) < 0.001 && routes.isMuted && set["main"]["muted"] == .bool(true))
        _ = try await remote("set_volume", ["gain": 1, "muted": false])
        #expect(routes.level == 1 && !routes.isMuted)
        for wrong: [String: Value] in [["gain": 3], ["gain": -1], ["db": 7], ["gain": 1, "db": 0]] {
            #expect(await remote.status("set_volume", wrong) == 400)
        }
        #expect(routes.level == 1)

        _ = try await remote("set_route", ["stem": "TC", "output": 1, "gain": 0.5])
        #expect(routes.stems["timecode"] == .init(pair: 0, level: 0.5))
        _ = try await remote("set_route", ["stem": "timecode", "device": .string(device.name), "muted": true])
        #expect(routes.stems["timecode"] == .init(pair: 0, level: 0.5, isMuted: true))
        #expect(await remote.status("set_route", ["stem": "timecode", "output": 2]) == 400)
        #expect(await remote.status("set_route", ["stem": "nothing"]) == 404)
        #expect(await remote.status("set_route", ["stem": "TC", "device": "nothing"]) == 404)
        #expect(await remote.status("set_route", ["stem": "TC"], as: .control) == 403)
        _ = try await remote("set_route", ["stem": "timecode", "remove": true])
        #expect(routes.stems["timecode"] == nil)
    }
}

@Test func eqPointsGoWhereTheyreDragged() throws {
    let size = CGSize(width: 480, height: 170)
    var band = OutputSetup.flat[0]
    EQPlot.move(&band, to: EQPlot.place(of: .init(frequency: 250, gain: -7), in: size), in: size)
    #expect(abs(band.frequency - 250) < 0.01 && abs(band.gain + 7) < 0.01 && band.q == 0.7 && !band.isBell)
    EQPlot.move(&band, to: CGPoint(x: 9_999, y: -50), in: size)
    #expect(band.frequency == 20_000 && band.gain == 18)
    EQPlot.move(&band, to: CGPoint(x: -5, y: 86), in: size)
    #expect(band.frequency == 20 && band.gain == 0, "near 0 dB is 0 dB")
    // one saved before a shelf could be a bell
    let old = try JSONDecoder().decode(
        OutputSetup.Band.self, from: Data(#"{"frequency": 90, "gain": 3, "q": 0.7}"#.utf8))
    #expect(old == .init(frequency: 90, gain: 3))
    band.isBell = true
    #expect(abs(band.response(at: 20, index: 0, sampleRate: 48_000) - band.gain) < 0.01)
}
