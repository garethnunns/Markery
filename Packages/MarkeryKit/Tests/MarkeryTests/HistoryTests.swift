import Testing

@testable import Markery
@testable import MarkeryModel

@MainActor @Test func theProjectIsShownAsItWas() async throws {
    try await withSong { document in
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
        document.goBack(to: added, onlySong: true)
        #expect(document.looking == nil && document.markers.map(\.time.seconds) == [0.1])
        document.undo()
        #expect(document.markers.map(\.time.seconds) == [0.2])
        #expect(PastEdit.all(document.history).dropFirst().first?.isUndone == true)
        // lyrics found meanwhile are for how it is now
        document.look(at: added)
        document.setLyrics(Lyrics.lines([HeardWord("Oh", 0, 1)]), of: try #require(document.song?.id))
        #expect(document.looking == nil && document.lyrics.count == 1 && document.error == nil)
    }
}

@MainActor @Test func editsAreSaidInWords() async throws {
    try await withSong { document in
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
