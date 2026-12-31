import Testing

@testable import Markery
@testable import MarkeryModel

@MainActor @Test func theProjectIsShownAsItWas() async throws {
    try await withTrack { document in
        document.addLane()
        document.addMarker(at: 0.1)
        let added = try #require(document.history.last)
        document.edit("Move marker", [Change(document.markers[0].id).setting(.time, Ticks(seconds: 0.2))])
        document.undo()
        document.redo()
        let past = PastEdit.all(document.history)
        #expect(past.prefix(3).map(\.label) == ["Redo Move marker", "Undo Move marker", "Move marker"])
        #expect(past.prefix(3).allSatisfy { !$0.isUndone })

        document.look(at: added)
        #expect(document.markers.map(\.time.seconds) == [0.1] && !document.canEdit && document.undoLabel == nil)
        let count = document.history.count
        document.addMarker(at: 0.3)
        #expect(document.error != nil && document.history.count == count, "the past can't be changed")
        document.error = nil
        document.look(at: nil)
        #expect(document.markers.map(\.time.seconds) == [0.2] && document.canEdit)

        document.look(at: added)
        document.goBack(to: added, onlyTrack: true)
        #expect(document.looking == nil && document.markers.map(\.time.seconds) == [0.1])
        document.undo()
        #expect(document.markers.map(\.time.seconds) == [0.2])
        #expect(PastEdit.all(document.history).dropFirst().first?.isUndone == true)
        // lyrics found meanwhile are for how it is now
        document.look(at: added)
        document.setLyrics(Lyrics.lines([HeardWord("Oh", 0, 1)]), of: try #require(document.track?.id))
        #expect(document.looking == nil && document.lyrics.count == 1 && document.error == nil)
    }
}

@MainActor @Test func editsAreSaidInWords() async throws {
    try await withTrack { document in
        document.addLane()
        document.addMarker(at: 0.1)
        let marker = document.markers[0]
        #expect(document.details(of: document.history.last!).lines == ["Added marker at 0:00.1"])
        document.edit("Move", [Change(marker.id).setting(.time, Ticks(seconds: 0.2)).setting(.name, "Hit")])
        #expect(
            document.details(of: document.history.last!).lines == [
                "Marker Hit: name none to Hit, time 0:00.1 to 0:00.2"
            ])
        document.edit("Delete", [.remove(marker.id)])
        #expect(document.details(of: document.history.last!).lines == ["Removed marker Hit"])
        document.undo()
        #expect(document.details(of: document.history.last!).lines == ["Put back marker Hit"])
    }
}

@MainActor @Test func oneOfTwoTheSameCanBeUndone() async throws {
    try await withTrack { document in
        document.addLane()
        document.addMarker(at: 0.1)
        document.addMarker(at: 0.3)
        let (a, b) = (document.markers[0].id, document.markers[1].id)
        document.edit("Move marker", [Change(a).setting(.time, Ticks(seconds: 0.2))])
        document.edit("Move marker", [Change(b).setting(.time, Ticks(seconds: 0.4))])
        @MainActor func latest(_ count: Int) -> [PastEdit] { Array(PastEdit.all(document.history).prefix(count)) }
        let first = latest(2)[1]
        #expect(document.summary(of: first.edit) == "Marker: time 0:00.1 to 0:00.2")
        #expect(document.summary(of: latest(1)[0].edit) == "Marker: time 0:00.3 to 0:00.4")

        document.undo(first)
        #expect(document.markers.map(\.time.seconds) == [0.1, 0.4] && document.error == nil)
        #expect(latest(3).map(\.label) == ["Undo Move marker", "Move marker", "Move marker"])
        #expect(latest(3).map(\.isUndone) == [false, false, true] && latest(3).map(\.isOff) == [true, false, true])
        // the other's next, and either row brings the first back
        #expect(document.undoLabel == "Move marker" && document.redoLabel == "Move marker")
        document.undo(latest(1)[0])
        #expect(document.markers.map(\.time.seconds) == [0.2, 0.4] && latest(1)[0].label == "Redo Move marker")
        document.undo(latest(4)[3])
        #expect(document.markers.map(\.time.seconds) == [0.1, 0.4])
        document.undo()
        #expect(document.markers.map(\.time.seconds) == [0.1, 0.3])
        #expect(latest(6).map(\.isUndone).suffix(2) == [true, true])

        document.edit("Move marker", [Change(a).setting(.time, Ticks(seconds: 0.25))])
        document.edit("Move marker", [Change(a).setting(.time, Ticks(seconds: 0.26))])
        document.undo(latest(2)[1])
        #expect(document.error != nil && document.markers.map(\.time.seconds).contains(0.26))
        document.error = nil
    }
}
