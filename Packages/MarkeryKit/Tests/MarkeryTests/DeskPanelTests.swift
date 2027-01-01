import AppKit
import MarkeryModel
import Testing

@testable import Markery
@testable import MarkeryFormats

@MainActor @Test func lanesAreMovedOnThePage() async throws {
    try await withTrack { document in
        for place in 0..<2 {
            document.addLane()
            document.addMarker(at: Double(place) * 0.1, in: document.lanes[place].id)
        }
        let (a, b) = (document.lanes[0].id, document.lanes[1].id)
        @MainActor func tracks() -> [GrandMA3.Track] {
            GrandMA3.tracks(
                document.deskSheet!, sections: true,
                styles: DeskStyles(UserDefaults(suiteName: "markery-tests")!).all(of: document.deskLanes, nil))
        }
        @MainActor func seats() -> [String: Int] { GrandMA3.seats(tracks(), kept: document.desk.executors, on: nil) }
        #expect(
            seats() == [a: 101, b: 102]
                && tracks()[0].sequence == "O_\(document.lanes[0].name.replacing(" ", with: "_"))")
        document.seat(a, on: 105, among: seats())
        #expect(seats() == [a: 105, b: 102], "the other stays where it was")
        document.seat(a, on: 102, among: seats())
        #expect(seats() == [a: 102, b: 105], "they change places")
        document.seat(b, on: 0, among: seats())
        #expect(seats() == [a: 102, b: 0])
        document.undo()
        #expect(seats() == [a: 102, b: 105])
        document.seatAll(tracks(), around: [101])
        #expect(seats() == [a: 102, b: 103])
        document.seat(a, on: 102, among: seats())
        #expect(document.history.last?.label == "Assign executors", "and nothing when it's there already")
    }
}

@Test func executorsAreWhereTheyAreOnAConsole() {
    let grid = DeskGrid(room: 1_500)
    #expect(grid.frame(of: 401)!.minY < grid.frame(of: 201)!.minY && grid.frame(of: 101)!.maxY == grid.size.height)
    #expect(grid.frame(of: 115)!.maxX <= grid.size.width + 0.01 && grid.frame(of: 116) == nil)
    #expect(DeskGrid(first: 15, room: 100).frame(of: 116)?.minX == 0 && grid.frame(of: 0) == nil)
    #expect(DeskGrid(room: 100).width == DeskGrid.least)
}

@MainActor @Test func tilesLightUpAsTheyreFired() {
    var track = GrandMA3.Track(lane: "Kick", sequence: "Kick")
    track.events = [.init(time: 1, cue: 1), .init(time: 2, cue: 2)]
    track.cues = [.init(number: 1, name: "Verse"), .init(number: 2, name: "Chorus")]
    #expect(DeskLights.state(of: track, at: 0.5).cue == nil)
    let now = DeskLights.state(of: track, at: 2)
    #expect(now.light == 1 && now.cue == "2 Chorus" && DeskLights.state(of: track, at: 1.9).light == 0)
    track.cues[1].name = "Cue 2"
    #expect(DeskLights.state(of: track, at: 2).cue == "Cue 2")
    (track.style, track.events) = (.stack, [.init(time: 1, cue: 1), .init(time: 2, cue: 2, isOff: true)])
    #expect(DeskLights.state(of: track, at: 1.9).light == 1 && DeskLights.state(of: track, at: 2).light == 0)
    (track.style, track.events) = (.fader, [.init(time: 0, level: 0), .init(time: 1, level: 50)])
    #expect(DeskLights.state(of: track, at: 3).level == 0.5)
}
