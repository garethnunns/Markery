import AppKit
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func aProjectHasStemTypesOfItsOwn() async throws {
    try await withDocument { document, songs in
        document.offer([songs.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let bass = try #require(document.stems.first { $0.name == "Bass" })
        document.askForType(for: [bass])
        var draft = try #require(document.typeAsked)
        draft.name = "bass"
        #expect(!document.canSave(draft), "there's one already")
        draft.name = " Three "
        draft.colour = "#3E8BFF"
        document.save(draft)
        #expect(document.undoLabel == "Add Three" && document.stemTypes.last?.name == "Three")
        let type = try #require(document.stems.first { $0.id == bass.id }?.type)
        #expect(type[.name] == "Three" && document.isOwn(type.id) && !document.isOwn("kick"))

        // files called after it are given it, and lanes can follow it
        document.offer([songs.appending(path: "Three.wav"), songs.appending(path: "Two.wav")], to: document.song)
        try await wait { document.isScanning }
        #expect(document.plan?.songs[0].stems.map(\.stemType) == [type.id, nil])
        document.plan = nil
        let lane = try #require(document.addLane(following: document.stemTypes.last))
        #expect(document.lanes.first { $0.id == lane }?.colour == "#3E8BFF")

        document.askToChange(type)
        draft = try #require(document.typeAsked)
        draft.name = "Brass"
        document.save(draft)
        #expect(document.stems.first { $0.id == bass.id }?.type?[.name] == "Brass" && document.ownTypes.count == 1)

        document.removeType(type.id)
        let left = try #require(document.stems.first { $0.id == bass.id })
        #expect(left.type == nil && left.colour == "#3E8BFF" && document.ownTypes.isEmpty)
        #expect(document.lanes.first { $0.id == lane }?.colour == "#3E8BFF")
        #expect(document.project[lane]?[.stemType] == nil)
        document.undo()
        #expect(document.ownTypes.map(\.name) == ["Brass"])
        document.removeType("kick")
        #expect(document.stems.contains { $0.type?.id == "kick" }, "Markery's own stay")
    }
    for icon in TypeDraft.icons {
        #expect(NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil, "\(icon)")
    }
}
