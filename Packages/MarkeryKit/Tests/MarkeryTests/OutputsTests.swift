import Foundation
import MarkeryEngine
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
