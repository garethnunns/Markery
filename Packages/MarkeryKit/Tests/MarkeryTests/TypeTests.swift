import AppKit
import MarkeryModel
import Testing

@testable import Markery

@MainActor @Test func aProjectHasStemTypesOfItsOwn() async throws {
    try await withDocument { document, tracks in
        document.offer([tracks.appending(path: "One")])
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
        document.offer([tracks.appending(path: "Three.wav"), tracks.appending(path: "Two.wav")], to: document.track)
        try await wait { document.isScanning }
        #expect(document.plan?.tracks[0].stems.map(\.stemType) == [type.id, nil])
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

@MainActor @Test func aNewTrackShowsNoEmptyLanes() async throws {
    try await withDocument { document, tracks in
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let types = ["kick", "snare"].map { id in StemType.all.first { $0.id == id }! }
        let made = types.compactMap { document.addLane(following: $0) }
        let own = try #require(document.addLane())
        #expect(document.hiddenLanes.isEmpty, "made here")

        // another track has none of them until they're used or asked for
        document.offer([tracks.appending(path: "Two.wav")])
        try await wait { document.isScanning }
        #expect(document.plan?.tracks[0].stems.map(\.stemType) == ["main"])
        document.performImport()
        try await wait { document.isImporting }
        #expect(document.stems.map(\.name) == ["Two"] && document.hiddenLanes == Set(made + [own]))
        document.show(try #require(document.lanes.first { $0.id == own }))
        #expect(document.hiddenLanes == Set(made) && document.chosenLane == own)

        document.toggle(.solo, of: document.stems, as: "Two", "Solo", "Unsolo")
        document.unsolo()
        #expect(!document.stems.contains(where: \.isSolo) && document.undoLabel == "Unsolo Two")
    }
}
