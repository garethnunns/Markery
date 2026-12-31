import AppKit
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func aMeterFallsSlowly() {
    let meters = Meters()
    var peaks: [String: SIMD2<Double>] = ["kick": [1, 0], "bass": [0.5, 0.5]]
    #expect(meters.levels(of: "kick", at: 10) { peaks } == [1, 0])
    peaks = ["kick": [0, 0.5], "bass": [0.8, 0.8]]
    #expect(meters.levels(of: "bass", at: 10) { peaks } == [0.5, 0.5], "all read together, once a frame")
    #expect(meters.levels(of: "bass", at: 10.5) { peaks } == [0.8, 0.8])
    // 40 dB a second, so 20 in half of one
    let kick = meters.levels(of: "kick", at: 10.5) { peaks }
    #expect(abs(kick.x - 0.1) < 0.001 && kick.y == 0.5)
    #expect(meters.levels(of: "snare", at: 11) { peaks } == .zero)
}

@MainActor @Test func mutedStemsMeterInGrey() async throws {
    try await withTrack { document in
        let stem = try #require(document.stems.first)
        #expect(Transport.isHeard(stem, among: document.stems))
        document.toggle(.muted, of: [stem], as: stem.name, "Mute", "Unmute")
        #expect(!Transport.isHeard(document.stems[0], among: document.stems))
        document.toggle(.solo, of: [document.stems[1]], as: "", "Solo", "Unsolo")
        #expect(Transport.isHeard(document.stems[1], among: document.stems))
    }
    let view = MeterView(frame: NSRect(x: 0, y: 0, width: 100, height: 5))
    view.levels = { [1] }
    view.refresh()
    #expect(view.travels == [Fader.travel(for: 1)])
    view.levels = { [1, 0] }
    view.refresh()
    #expect(view.travels == [Fader.travel(for: 1), 0])
    #expect(StemFader.caught(0.905) == StemFader.unity && StemFader.caught(0.8) == 0.8 && StemFader.caught(2) == 1)
}
