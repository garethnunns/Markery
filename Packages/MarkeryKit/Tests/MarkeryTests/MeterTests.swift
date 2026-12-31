import AppKit
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func aMeterFallsSlowly() {
    let meters = Meters()
    var peaks = ["kick": 1.0, "bass": 0.5]
    #expect(meters.level(of: "kick", at: 10) { peaks } == 1)
    peaks = ["kick": 0, "bass": 0.8]
    #expect(meters.level(of: "bass", at: 10) { peaks } == 0.5, "all read together, once a frame")
    #expect(meters.level(of: "bass", at: 10.5) { peaks } == 0.8)
    // 40 dB a second, so 20 in half of one
    #expect(abs(meters.level(of: "kick", at: 10.5) { peaks } - 0.1) < 0.001)
    #expect(meters.level(of: "snare", at: 11) { peaks } == 0)
}

@MainActor @Test func mutedStemsMeterInGrey() async throws {
    try await withTrack { document in
        let stem = try #require(document.stems.first)
        #expect(Transport.isHeard(stem, among: document.stems))
        document.toggle(.muted, of: [stem], as: stem.name, "Mute", "Unmute")
        #expect(!Transport.isHeard(document.stems[0], among: document.stems))
        if document.stems.count > 1 {
            document.toggle(.solo, of: [document.stems[1]], as: "", "Solo", "Unsolo")
            #expect(Transport.isHeard(document.stems[1], among: document.stems))
        }
    }
    let view = MeterView(frame: NSRect(x: 0, y: 0, width: 100, height: 4))
    view.level = { 1 }
    view.refresh()
    #expect(view.travel == Fader.travel(for: 1))
    #expect(StemFader.caught(0.905) == StemFader.unity && StemFader.caught(0.8) == 0.8 && StemFader.caught(2) == 1)
}
