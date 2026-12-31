import AppKit
import MarkeryEngine
import MarkeryModel
import PDFKit
import Testing

@testable import Markery

@MainActor @Test func nothingChangesInShowMode() async throws {
    try await withSong { document in
        document.addMarker(at: 0.1)
        #expect(document.canLock)
        document.lock(true)
        defer { document.lock(false) }
        let before = document.history.count
        document.addMarker(at: 0.2)
        document.addSection(at: 0)
        document.undo()
        document.addTrack()
        #expect(document.history.count == before && document.markers.count == 1 && document.error == nil)
        #expect(!document.canEdit && document.undoLabel == nil)

        // it still plays and moves around
        try await wait { document.transport.isLoading }
        document.transport.seek(to: 0.3)
        #expect(document.transport.position == 0.3)

        // and is still on if it's opened again
        let again = Document(
            try ProjectFile(opening: document.url, person: "me", memory: document.url.appending(path: "../memory2")))
        #expect(again.isLocked)
        again.close()

        document.lock(false)
        document.undo()
        #expect(document.markers.isEmpty)
    }
}

@MainActor @Test func theShowViewCountsDown() async throws {
    try await withSong { document in
        document.addSection(at: 0)
        document.addMarker(at: 0.25)
        document.addMarker(at: 0.4)
        document.addStack()
        let lanes = LiveLanes(
            "test", hasHits: false, defaults: try #require(UserDefaults(suiteName: "live-\(UUID())")))
        var now = Upcoming(in: document, at: 0, lanes: lanes)
        #expect(now.section?.label == document.sections[0].label && now.cues.map(\.seconds) == [0.25, 0.4])
        // one at the playhead has been
        now = Upcoming(in: document, at: 0.25, lanes: lanes)
        #expect(now.cues.map(\.seconds) == [0.4] && now.gone > 0)
        #expect(document.lanes.map(lanes.has) == [true, false])
    }
    #expect(
        [65, 60, 59.2, 9.96, 9.9, 0.04, -1].map(Upcoming.countdown) == [
            "1:05", "1:00", "1:00", "10", "9.9", "0.0", "0.0",
        ])
}

@MainActor @Test func theWaterfallFallsToTheLine() async throws {
    try await withSong { document in
        document.addMarker(at: 0.4)
        let view = WaterfallView(document)
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 500)
        #expect(view.columns.count == 1)
        #expect(view.y(0.4, at: 0) < view.y(0.4, at: 0.2) && view.y(0.4, at: 0.4) == view.line)
        let was = view.ahead
        defer { view.zoom(was / view.ahead) }
        view.zoom(1000)
        #expect(view.ahead == WaterfallView.ahead.upperBound)
    }
}

@MainActor @Test func mediaIsListedCollectedAndFoundAgain() async throws {
    try await withDocument { document, songs in
        document.offer([songs.appending(path: "Two.wav"), songs.appending(path: "Three.wav")])
        try await wait { document.isScanning }
        for song in document.plan!.songs.indices {
            for stem in document.plan!.songs[song].stems.indices {
                document.plan!.songs[song].stems[stem].copies = false
            }
        }
        document.performImport()
        try await wait { document.isImporting }
        #expect(document.mediaRows().map(\.place) == [.linked, .linked])
        #expect(document.mediaRows().map(\.used) == ["Three", "Two"])
        // on the same disk it takes no more room
        #expect(document.room(for: document.mediaRows()) == 0)

        // one that has gone is found again, if it's the same
        let moved = songs.appending(path: "Moved")
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: songs.appending(path: "Two.wav"), to: moved.appending(path: "Two.wav"))
        var row = try #require(document.mediaRows().last)
        #expect(row.place == .missing && row.isLost && !row.canCollect)
        document.relink(row, to: songs.appending(path: "One/Kick.wav"))
        // the made-up songs are all silence, so only the size and what's in it count
        #expect(document.mediaRows().last?.place == .linked)
        document.undo()
        document.relink([row], in: songs)
        #expect(document.mediaRows().last?.url?.lastPathComponent == "Two.wav")

        let other = songs.appending(path: "Other.wav")
        try Data(repeating: 1, count: 100).write(to: other)
        document.relink(row, to: other)
        #expect(document.error != nil)
        document.error = nil

        let before = document.history.count
        document.collect(document.mediaRows())
        try await wait { document.isImporting }
        #expect(document.mediaRows().map(\.place) == [.copied, .copied] && document.history.count == before + 1)
        try FileManager.default.removeItem(at: moved)
        #expect(document.mediaRows().map(\.place) == [.copied, .copied])
        document.undo()
        row = try #require(document.mediaRows().last)
        #expect(row.place == .missing)
        #expect(!Document.isOnline(songs.appending(path: "Three.wav")))
    }
}

@MainActor @Test func lanesAreSavedToStartAnotherProjectWith() async throws {
    let name = "templates-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let templates = LaneTemplates(defaults)
    try await withDocument { first, _ in
        let kick = try #require(StemType.all.first { $0.id == "kick" })
        first.addLane(following: kick)
        first.addStack()
        first.addLane()
        first.edit("Fade", [Change(first.lanes[2].id).setting(.sends, "note 1 60 127")])
        first.saveLanes(as: " Usual ", in: templates)
    }
    // read back as they'd be the next time
    let template = try #require(LaneTemplates(defaults)["usual"])
    #expect(template == templates.all[0] && template.lanes.count == 3 && template.name == "Usual")
    try await withDocument { second, _ in
        second.addLane(following: StemType.all.first { $0.id == "kick" })
        let own = second.lanes[0].id
        second.addLanes(template)
        // the Kick it has stays as it is
        #expect(second.lanes.map(\.name) == template.lanes && second.lanes[0].id == own)
        #expect(second.lanes[1].isStack && second.lanes[2].item[.sends] == "note 1 60 127")
        let count = second.history.count
        second.addLanes(template)
        #expect(second.history.count == count)
        second.undo()
        #expect(second.lanes.count == 1)
        second.addLanes(template)
        #expect(second.lanes.count == 3)
    }
    templates.remove("Usual")
    #expect(LaneTemplates(defaults).all.isEmpty)
}

@MainActor @Test func aCountInIsTheBarsBefore() throws {
    let name = "routes-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    // what an earlier Markery saved, with no metronome in it
    defaults.set(Data(#"{"level":0.5,"isMuted":false,"pairs":{},"stems":{}}"#.utf8), forKey: "routes")
    let routes = Routes(defaults)
    #expect(routes.level == 0.5 && routes.metronome == .init())
    let transport = Transport(routes: routes)
    defer { transport.close() }
    #expect(transport.countIn(to: 4) == 0)
    routes.metronome.bars = 1
    #expect(transport.countIn(to: 4) == 0, "there's no beat grid")
    transport.tempo = TempoMap([Tempo(id: "a", time: Ticks(0), bpm: 120, signature: .init(4, 4))])
    #expect(abs(transport.countIn(to: 4) - 2.02) < 1e-9)
    // before the first bar, it's counted back from it
    #expect(abs(transport.countIn(to: 0) - 2.02) < 1e-9)
    // from between two beats, it's still the grid's beats that are heard
    #expect(abs(transport.countIn(to: 4.2) - 1.72) < 1e-9)
    routes.metronome.bars = 2
    #expect(abs(transport.countIn(to: 4) - 4.02) < 1e-9)
    #expect(Routes(defaults).metronome.bars == 2)
}

@MainActor @Test func aCueSheetIsLaidOutOnPages() async throws {
    try await withSong { document in
        document.addSection(at: 0)
        document.addMarker(at: 0.2)
        let lane = document.lanes[0]
        let song = try #require(document.song)
        document.edit(
            "Fill it",
            [
                Change(document.markers[0].id).setting(.name, "Blackout").setting(.number, "12").setting(
                    .note, "On the \(String(repeating: "very ", count: 60))last hit")
            ]
                + (0..<90).map {
                    Change(new: .marker).setting(.song, song.id).setting(.lane, lane.id).setting(
                        .time, Ticks(seconds: 0.21 + Double($0) / 500)
                    ).setting(.name, "Cue \($0)")
                }
                + [Change(new: .note).setting(.song, song.id).setting(.text, "Check the haze")])
        document.addStack()
        let lanes = LiveLanes(
            "test", hasHits: false, defaults: try #require(UserDefaults(suiteName: "print-\(UUID())")))
        let printed = document.printed([song], lanes: lanes, hasNotes: true)
        let rows = printed.tracks[0].rows
        // the note for the whole track, the section, then what's in it
        #expect(rows.count == 93 && rows[0].kind == .note && rows[1].kind == .section && rows[2].number == "12")
        #expect(rows[2].timecode == document.timecode(at: 0.2).description)
        #expect(document.printed([song], lanes: lanes, hasNotes: false).tracks[0].rows.count == 92)

        let pages = try #require(PDFDocument(data: printed.pdf(on: CGSize(width: 595, height: 842))))
        #expect(pages.pageCount >= 2)
        let text = (0..<pages.pageCount).compactMap { pages.page(at: $0)?.string }
        #expect(
            text[0].contains("Blackout") && text[0].contains("Check the haze")
                && text[0].contains("1 of \(pages.pageCount)"))
        #expect(text.last?.contains("Cue 89") == true && text.last?.contains("continued") == true)
    }
}

/// Drawn whether or not NDI's installed, and with neither panel open.
@MainActor @Test func theShowViewIsDrawnForNDI() async throws {
    let output = NDIOutput(try #require(UserDefaults(suiteName: "ndi-\(UUID())")))
    func picture(_ source: NDIOutput.Source, _ document: Document?) throws -> Data {
        let row = NDISender.width * 4
        let context = try #require(
            CGContext(
                data: nil, width: NDISender.width, height: NDISender.height, bitsPerComponent: 8, bytesPerRow: row,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        output.draw(source, of: document, in: context)
        return Data(bytes: try #require(context.data), count: row * NDISender.height)
    }
    try await withSong { document in
        let empty = try picture(.show, nil)
        document.addSection(at: 0)
        document.addMarker(at: 0.25)
        let (show, waterfall) = (try picture(.show, document), try picture(.waterfall, document))
        #expect(show != empty && waterfall != empty && show != waterfall)
        // the background's in the corner: dark, then light
        #expect(show[0] < 80)
        output.settings.isLight = true
        #expect(try picture(.show, document)[0] > 200)
    }
}
