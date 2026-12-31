import MarkeryEngine
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func lanesMarkersAndSectionsSendCues() async throws {
    try await withTrack { document in
        let lane = try #require(document.addLane())
        document.addMarker(at: 0.2, in: lane)
        document.addMarker(at: 0.1, in: lane)
        document.addSection(at: 0.1)
        #expect(document.timedCues.isEmpty)
        document.setSends([lane: "program 1 {number}"], sections: "osc /go/{number}")
        #expect(document.undoLabel == "Change MIDI and OSC cues" && document.sectionsSend == "osc /go/{number}")
        let section = CueMessage("osc /go/1")!.ready(number: nil, name: "")!
        // neither marker has a number yet
        #expect(document.timedCues.map(\.message) == [section])
        let shown = document.lanes.first { $0.id == lane }!
        #expect(document.unsent(in: shown, sending: "program 1 {number}") == 2)
        #expect(document.unsent(in: shown, sending: "note 1 2 3") == 0)
        document.change(document.markers[0], name: "", number: "7", note: "", time: document.markers[0].time)
        document.change(
            document.markers[1], name: "", number: "", note: "", sends: "note 1 60 100", time: document.markers[1].time)
        #expect(
            document.timedCues.map(\.message) == [
                section, .program(channel: 0, program: 7), .note(channel: 0, note: 60, velocity: 100),
            ])
        #expect(document.transport.cues == document.timedCues)
        #expect(document.timedCues.map { ($0.seconds * 1000).rounded() } == [100, 100, 200])
        document.change(document.sections[0], name: "A", sends: "osc /own")
        #expect(document.timedCues[0].message == CueMessage("osc /own")!.ready(number: nil, name: ""))
        document.change(document.sections[0], name: "A", sends: "")
        #expect(document.timedCues[0].message == section)
        let label = document.undoLabel
        document.setSends([lane: "program 1 {number}"], sections: "osc /go/{number}")
        #expect(document.undoLabel == label, "nothing changed, so there's nothing to undo")
        document.setSends([lane: ""], sections: "")
        #expect(document.timedCues.count == 1)
    }
}
