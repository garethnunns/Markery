import AVFoundation
import AppKit
import MarkeryFormats
import MarkeryModel
import Testing

@testable import Markery

@MainActor private func take(_ document: Document, _ urls: [URL], into track: Item? = nil) async throws {
    document.offer(urls, to: track)
    try await wait { document.isScanning }
}

private func longer(_ url: URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 28_800)!
    buffer.frameLength = 28_800
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
}

@MainActor private func finish(_ document: Document) async throws {
    document.performImport()
    try await wait { document.isImporting }
    #expect(document.plan == nil && document.error == nil)
}

@MainActor @Test func aTrackGoesOutAndComesBack() async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        // the same silence twice would only be kept once
        try longer(tracks.appending(path: "One/Kick.wav"))
        try await take(document, [tracks.appending(path: "One")])
        try await finish(document)
        document.addMarker(at: 0.1)
        document.addMarker(at: 0.3)
        document.addSection(at: 0)
        document.setStartTimecode("01:00:00:00")
        let first = try #require(document.track)

        // the audio goes beside it, under its own names
        let out = tracks.deletingLastPathComponent().appending(path: "Out/One.rpp")
        try FileManager.default.createDirectory(
            at: out.deletingLastPathComponent().appending(path: "One Audio"), withIntermediateDirectories: true)
        let own = out.deletingLastPathComponent().appending(path: "One Audio/Kick.wav")
        try Data("somebody's own".utf8).write(to: own)
        for _ in 1...2 { try await document.export(first, ExportChoice(), to: out) }
        let there = try FileManager.default.contentsOfDirectory(atPath: own.deletingLastPathComponent().path).sorted()
        #expect(there == ["Bass.wav", "Kick 2.wav", "Kick.wav"], "written twice, kept once")
        #expect(try Data(contentsOf: own) == Data("somebody's own".utf8))

        // with audio it's a track of its own
        try await take(document, [out])
        let track = try #require(document.plan?.tracks.first)
        #expect(document.unreadable.isEmpty && track.existing == nil && track.stems.count == 2)
        #expect(track.parts.isSuperset(of: [.markers, .sections, .start]))
        try await finish(document)
        let new = try #require(document.track)
        #expect(new.id != first.id && new[.startTimecode] == first[.startTimecode])
        #expect(document.stems.map(\.name) == ["Bass", "Kick"] && document.stems.allSatisfy { $0.url != nil })
        #expect(document.markers.map { ($0.time.seconds * 1_000).rounded() } == [100, 300])
        #expect(document.lanes.count == 1 && document.sections.count == 1)
        document.undo()
        #expect(document.project[new.id]?.isRemoved == true && document.project.all(.marker).count == 2, "one step")
    }
}

@MainActor @Test func aTableGoesIntoTheTrackThatIsOpen() async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        try await take(document, [tracks.appending(path: "One")])
        try await finish(document)
        document.addMarker(at: 0.1)
        let track = try #require(document.track)
        let table = tracks.deletingLastPathComponent().appending(path: "Cues.csv")
        var choice = ExportChoice()
        (choice.destination, choice.times) = (.table, .seconds)
        try await document.export(track, choice, to: table)

        // the same again adds nothing
        try await take(document, [table])
        #expect(document.plan?.tracks.first?.existing == track.id && document.plan?.tracks.first?.stems.isEmpty == true)
        try await finish(document)
        #expect(document.markers.count == 1)

        try Data("Name,Start,Lane\nGo,0.2,Video\nStop,0.4,Video\n".utf8).write(to: table)
        try await take(document, [table])
        document.plan?.tracks[0].replaces = true
        try await finish(document)
        #expect(
            document.track?.id == track.id && document.markers.map(\.time) == [0.2, 0.4].map { Ticks(seconds: $0) })
        #expect(document.lanes.map(\.name) == ["Cues", "Video"] && document.undoLabel == "Import markers")
        document.undo()
        #expect(document.markers.count == 1)

        try Data("nothing of use".utf8).write(to: table)
        document.offer([table])
        #expect(document.plan == nil && document.error?.hasPrefix("Cues.csv couldn't be read.") == true)
    }
}

@MainActor @Test func aTrackGoesToAVideoEditor() async throws {
    let layout = Layouts.shared.last
    defer { Layouts.shared.last = layout }
    try await withDocument { document, tracks in
        try await writeVideo(tracks.appending(path: "One/Film.mov"), frames: 10)
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting || document.transport.isLoading }
        document.addLane()
        document.addMarker(at: 0.1)
        document.addLane()
        document.addMarker(inLane: 1, at: 0.2)
        document.addLyric()
        let folder = tracks.appending(path: "Out")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "One.xml")
        let track = try #require(document.track)
        var choice = ExportChoice()
        (choice.destination, choice.without) = (.premiere, [document.lanes[1].id])
        try await document.export(track, choice, to: url)
        let xml = try XMLDocument(contentsOf: url)
        #expect(try xml.nodes(forXPath: "//clipitem/marker").count == 1)
        #expect(try xml.nodes(forXPath: "//sequence/media/video/format//width").first?.stringValue == "64")
        let paths = try xml.nodes(forXPath: "//file/pathurl").compactMap(\.stringValue)
        #expect(paths.count == 4 && paths.contains { $0.hasSuffix("Clear%2064x64.png") })
        for path in paths {
            let file = try #require(URL(string: path)).path
            #expect(FileManager.default.fileExists(atPath: file) && !file.contains(".markery/"))
        }
        let words = try String(contentsOf: folder.appending(path: "One Lyrics.srt"), encoding: .utf8)
        #expect(words.hasPrefix("1\n00:00:00,") && words.contains("New line"))
        let script = folder.appending(path: "One.jsx")
        (choice.destination, choice.media, choice.sections) = (.afterEffects, false, false)
        choice.without = Set(document.lanes.map(\.id))
        try await document.export(track, choice, to: script)
        let text = try String(contentsOf: script, encoding: .utf8)
        #expect(text.contains("\"files\":[]") && text.contains("\"lanes\":[]") && text.contains("\"width\":64"))
    }
}

@MainActor @Test func stemsGoToAnyProgram() async throws {
    try await withTrack { document in
        let track = try #require(document.track)
        let sound = document.stems.filter { !$0.isVideo }
        let late = try #require(sound.first)
        let clip = try #require(late.clip)
        document.edit("Move", [Change(clip.id).setting(.time, Ticks(seconds: 0.5))])
        document.edit("Rename", sound.map { Change($0.id).setting(.name, "A/B") })
        let place = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }

        let folder = try await document.exportStems(of: track, in: place)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(sound.count == 2 && names == ["A-B 2.wav", "A-B.wav"])
        let made = try AVAudioFile(forReading: folder.appending(path: "A-B.wav"))
        let seconds = Double(made.length) / made.fileFormat.sampleRate
        let end = try #require(document.stems.first { $0.id == late.id }).end
        #expect(abs(seconds - end) < 0.001 && end > 0.5, "with silence until it comes in")
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: made.processingFormat, frameCapacity: 1_000))
        try made.read(into: buffer)
        #expect((0..<1_000).allSatisfy { buffer.floatChannelData![0][$0] == 0 })

        let again = try await document.exportStems(of: track, in: place)
        #expect(again != folder, "nothing that's there is replaced")
    }
}

@MainActor @Test func severalTracksGoInAFolder() async throws {
    try await withTrack { document in
        document.addMarker(at: 0.1)
        let first = try #require(document.track)
        document.edit(
            "Add",
            ["same", "bare"].map { Change(new: .track, id: $0).setting(.name, $0 == "bare" ? "Bare" : first[.name]) }
                + [
                    Change(new: .marker, id: "other").setting(.track, "same").setting(.name, "Go")
                        .setting(.lane, document.lanes[0].id).setting(.time, Ticks(seconds: 1))
                ])
        let all = [first] + ["same", "bare"].compactMap { document.project[$0] }
        let place = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        func names(_ folder: URL) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        }
        let name = Document.fileName(first[.name] ?? "")

        var choice = ExportChoice()
        choice.destination = .table
        let (folder, empty) = try await document.export(all, choice, in: place)
        #expect(try names(folder) == ["\(name) 2.csv", "\(name).csv"] && empty == ["Bare"])
        #expect(try String(contentsOf: folder.appending(path: "\(name) 2.csv"), encoding: .utf8).contains("Go"))
        #expect(try await document.export(all, choice, in: place).folder != folder, "nothing that's there is replaced")

        choice.destination = .stems
        let stems = try await document.export(all, choice, in: place)
        #expect(try names(stems.folder) == ["\(name) Stems"] && stems.empty == [first[.name], "Bare"])

        // with nothing in any of them, nothing's left behind
        let before = try names(place)
        await #expect(throws: FormatError.self) { try await document.export([all[2]], choice, in: place) }
        #expect(try names(place) == before)
    }
}

@Test func whatWasExportedLastIsKept() throws {
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(ExportChoice(defaults).lyrics && ExportChoice(defaults).destination == .reaper)
    var choice = ExportChoice()
    (choice.destination, choice.lyrics, choice.without, choice.times) = (.table, false, ["a"], .timecode)
    choice.keep(defaults)
    let kept = ExportChoice(defaults)
    #expect(
        kept.destination == .table && !kept.lyrics && kept.media && kept.without == ["a"] && kept.times == .timecode)
}

@MainActor @Test func anotherProjectGivesWhatsAsked() async throws {
    try await withDocument { document, tracks in
        let folder = tracks.deletingLastPathComponent()
        let other = try ProjectFile.create(
            at: folder.appending(path: "Last year.markery"), name: "Last year", person: "bob",
            memory: folder.appending(path: "elsewhere"))
        try other.perform(
            "Fill",
            [
                Change(new: .lane, id: "lx").setting(.name, "Lighting").setting(.order, "1"),
                Change(new: .lane, id: "spare").setting(.name, "Spare").setting(.order, "2"),
                Change(new: .track, id: "a").setting(.name, "Lanterns"),
                Change(new: .track, id: "b").setting(.name, "Paper"),
                Change(new: .marker, id: "m").setting(.track, "a").setting(.lane, "lx").setting(
                    .time, Ticks(seconds: 1)),
            ])
        document.offer([other.url])
        #expect(document.exchange == .importing && document.error == nil)

        // the lanes that are used are ticked until somebody says
        var choice = ProjectImportSheet.Choice()
        choice.tracks = ["a"]
        #expect(choice.taking(from: other.project).lanes == ["lx"])
        choice.lanes["spare"] = true
        choice.parts.remove(.markers)
        #expect(choice.taking(from: other.project).lanes == ["spare"])
        choice.parts.insert(.markers)

        document.take(choice.taking(from: other.project), from: other) { #expect($0 != nil) }
        try await wait { document.isImporting }
        #expect(document.track?[.name] == "Lanterns" && document.markers.count == 1)
        #expect(document.lanes.map(\.name) == ["Lighting", "Spare"] && document.hiddenLanes.isEmpty)
        #expect(document.rows(in: document.lists[0]).count == 1)
        document.undo()
        #expect(document.track == nil && document.lanes.isEmpty)

        document.exchange = nil
        document.offer(project: document.url)
        #expect(document.error == "That's this project." && document.exchange == nil)
    }
}

@MainActor @Test func macrosSayWhatTheyWillDo() {
    #expect(GrandMA3MacrosSheet.macros.count == ControlAction.allCases.count - ControlAction.lanes)
    #expect(GrandMA3MacrosSheet.macros[1] == .init(name: "Markery Play", address: "/markery/play"))
    // OSC is only opened as far as it has to be
    #expect(GrandMA3MacrosSheet.reach(for: "127.0.0.1", now: .off) == .thisMac)
    #expect(GrandMA3MacrosSheet.reach(for: "127.0.0.1", now: .network) == nil)
    #expect(GrandMA3MacrosSheet.reach(for: "10.0.0.5", now: .thisMac) == .network)
}

@MainActor @Test func cuePilotGoesToItsOwnTracks() async throws {
    func sheet(_ id: String, _ name: String, _ lanes: [String]) -> TrackSheet {
        var sheet = TrackSheet(name: name)
        sheet.source = "cuepilot:\(id)"
        (sheet.start, sheet.tempo) = (Ticks(seconds: 3_600), [Tempo(id: "", time: Ticks(0), bpm: 120)])
        sheet.lanes = lanes.map {
            var marker = TrackSheet.Marker(name: "CAM01", time: Ticks(seconds: 1))
            marker.source = "cuepilot:\(id)-\($0)"
            return TrackSheet.Lane(name: $0, markers: [marker])
        }
        sheet.list = .init(source: "cuepilot:day", name: "Day 1")
        return sheet
    }
    let show = CuePilot.Show(
        name: "Show",
        rundowns: [
            .init(id: "day", name: "Day 1", tracks: [sheet("a", "One", ["ME1", "ME2"]), sheet("b", "One", ["ME1"])]),
            .init(id: "old", name: "Day 0", tracks: [sheet("c", "One", ["ME3"])]),
        ])
    var choice = FromCuePilotSheet.Choice()
    choice.tracks = ["cuepilot:a", "cuepilot:b"]
    #expect(choice.lanes(in: show).map(\.name) == ["ME1", "ME2"] && choice.lanes(in: show).map(\.count) == [2, 1])
    choice.without = ["ME2"]
    let sheets = choice.sheets(from: show)
    #expect(sheets.map { $0.lanes.map(\.name) } == [["ME1"], ["ME1"]])

    try await withDocument { document, tracks in
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let one = try #require(document.track)

        // the first goes with the audio that's here, and the other of its name doesn't
        document.offer(sheets, to: nil)
        try await wait { document.isScanning }
        #expect(document.plan?.tracks.map(\.existing) == [one.id, nil])
        #expect(document.plan?.tracks[0].parts == [.markers, .tempo, .start])
        document.performImport()
        try await wait { document.isImporting }
        #expect(document.project.all(.track).count == 2)

        // after that they go by where they came from, whatever they're called
        document.edit("Rename", [Change(one.id).setting(.name, "Uno")])
        document.offer(sheets, to: nil)
        try await wait { document.isScanning }
        #expect(document.plan?.tracks.allSatisfy { $0.existing != nil } == true)
        #expect(document.plan?.tracks[0].existing == one.id && document.plan?.tracks[0].parts == [.markers])
        document.cancelImport()
    }
}

@MainActor @Test func listsAreRundownsInOneCuePilotFile() async throws {
    try await withDocument { document, folder in
        let first = try #require(document.lists.first)
        let ids = try (1...3).map { _ in try #require(document.addTrack(to: first)) }
        let tracks = document.project.all(.track)
        for (place, track) in tracks.enumerated() {
            document.edit("Name", [Change(track.id).setting(.name, "Song \(place + 1)")])
        }
        let named = document.rows(in: first).map(\.track)
        #expect(ids.count == 3 && named.count == 3)
        // two of them are in another list as well
        document.addList("Encore", with: Array(named.prefix(2)))
        for track in named {
            document.selection = document.rows(in: first).first { $0.track.id == track.id }?.id
            document.addSection(at: 1)
        }
        var choice = ExportChoice()
        choice.destination = .cuePilot
        let file = folder.appending(path: "Show.cue")
        @MainActor func rundowns(_ tracks: [Item]) throws -> [Int] {
            try document.exportCuePilot(tracks, choice, to: file)
            return try CuePilot.read(try Data(contentsOf: file)).rundowns.map(\.tracks.count)
        }
        #expect(try rundowns(named) == [3, 2], "both lists are all there")
        #expect(try rundowns(Array(named.prefix(2))) == [2], "only the second is")
        #expect(try rundowns([named[0], named[2]]) == [2], "neither is, so each is in its first")
        choice.sections = false
        #expect(throws: FormatError.self) { try document.exportCuePilot(named, choice, to: file) }
    }
}
