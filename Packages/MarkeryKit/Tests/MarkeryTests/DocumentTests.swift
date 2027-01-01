import AVFoundation
import AppKit
import MarkeryModel
import MarkeryStems
import Testing

@testable import Markery

@Test func fadersGoBothWays() {
    #expect(Fader.gain(at: 0) == 0 && Fader.travel(for: 0) == 0)
    #expect(abs(Fader.gain(at: Fader.travel(for: 1)) - 1) < 1e-9)
    #expect(abs(Fader.gain(at: 1) - 1.995) < 0.001)
    #expect([0, 1, 0.5].map(Fader.text) == ["-∞", "0.0", "-6.0"])
}

@Test func clocks() {
    #expect([0, 59.99, 187.46].map { clock($0) } == ["0:00", "0:59", "3:07"])
    #expect(clock(187.46, places: 1) == "3:07.4")
}

/// A project with a folder of tracks beside it, to import.
@MainActor func withDocument(_ body: @MainActor (Document, URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "markery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    for name in ["One/Kick", "One/Bass", "Two", "Three"] {
        let url = folder.appending(path: "Songs/\(name).wav")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000)!
        buffer.frameLength = 24_000
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }
    let file = try ProjectFile.create(
        at: folder.appending(path: "Show.markery"), name: "Show", person: "ann",
        memory: folder.appending(path: "memory"))
    try file.start(as: "Ann")
    let document = Document(file)
    defer { document.close() }
    try await body(document, folder.appending(path: "Songs"))
}

@MainActor func wait(while isBusy: () -> Bool) async throws {
    while isBusy() { try await Task.sleep(for: .milliseconds(5)) }
}

@MainActor @Test func tracksGoInAndCanBeChanged() async throws {
    try await withDocument { document, tracks in
        #expect(document.undoLabel == nil && document.track == nil)
        document.offer([tracks])
        try await wait { document.isScanning }
        #expect(document.plan?.tracks.map(\.name) == ["One", "Three", "Two"])
        document.performImport()
        try await wait { document.isImporting }
        #expect(document.plan == nil && document.error == nil)
        let list = try #require(document.lists.first)
        @MainActor func names() -> [String?] { document.rows(in: list).map { $0.track[.name] } }
        #expect(names() == ["One", "Three", "Two"])
        #expect(document.track?[.name] == "One" && document.stems.map(\.name) == ["Bass", "Kick"])
        #expect(document.stems.allSatisfy { $0.url != nil } && document.length == 0.5)

        document.move([0], to: 3, in: list)
        #expect(names() == ["Three", "Two", "One"])
        document.move([1, 2], to: 0, in: list)
        #expect(names() == ["Two", "One", "Three"])
        #expect(document.undoLabel == "Move 2 tracks")
        document.undo()
        document.undo()
        #expect(names() == ["One", "Three", "Two"])

        document.set(.muted, true, of: document.stems[1], "Mute")
        #expect(document.stems.map(\.isMuted) == [false, true])
        document.remove(try #require(document.track))
        #expect(names() == ["Three", "Two"] && document.track == nil && document.stems.isEmpty)
        document.undo()
        #expect(names() == ["One", "Three", "Two"] && document.stems.count == 2)
    }
}

/// A drag, as AppKit tells a view about one.
@MainActor private final class Drag: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard = NSPasteboard(name: .init(UUID().uuidString))
    let draggingSourceOperationMask: NSDragOperation = [.copy, .generic]
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    let draggedImage: NSImage? = nil
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    init(_ url: URL, at place: NSPoint, in window: NSWindow) {
        draggingDestinationWindow = window
        draggingLocation = place
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects([url as NSURL])
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    /// Drops it on the front view there that wants it, and answers whether one
    /// did.
    func drop() -> Bool {
        func views(in view: NSView) -> [NSView] { view.subviews.reversed().flatMap(views) + [view] }
        let all = draggingDestinationWindow?.contentView.map(views) ?? []
        for view in all
        where !view.registeredDraggedTypes.isEmpty && view.convert(view.bounds, to: nil).contains(draggingLocation) {
            if !view.draggingEntered(self).isEmpty, !view.draggingUpdated(self).isEmpty,
                view.prepareForDragOperation(self)
            {
                let done = view.performDragOperation(self)
                view.concludeDragOperation(self)
                return done
            }
        }
        return false
    }
}

@MainActor @Test func filesCanBeDroppedOnTheWindow() async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        // whatever was open last on this Mac
        document.layout = Layout()
        let window = ProjectWindow(document) { _ in }
        let frame = try #require(window.window)
        @MainActor func settle() async throws {
            frame.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
        }
        let sidebar = NSPoint(x: 100, y: 200)
        let middle = NSPoint(x: 1100, y: 100)

        // an empty project, then onto the list, then onto a track
        for (place, existing) in [(middle, false), (sidebar, false), (middle, true)] {
            try await settle()
            #expect(Drag(tracks.appending(path: "One"), at: place, in: frame).drop())
            // the files are handed over a moment later
            let end = ContinuousClock.now + .seconds(20)
            try await wait { document.plan == nil && .now < end }
            let plan = try #require(document.plan)
            #expect((plan.tracks[0].existing != nil) == existing)
            #expect(plan.tracks[0].stems.map(\.name) == ["Bass", "Kick"])
            #expect((plan.tracks[0].version != nil) == existing)
            document.performImport()
            try await wait { document.isImporting }
        }
        // it has both of them already, so the last was a new version
        #expect(document.project.all(.track).count == 2 && document.stems.count == 2 && document.versions.count == 2)
    }
}

@MainActor @Test func spaceIsTheTextsWhileANameIsTyped() async throws {
    _ = NSApplication.shared
    try await withDocument { document, tracks in
        document.offer([tracks])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let window = ProjectWindow(document) { _ in }
        let frame = try #require(window.window)
        let menu = MainMenu.make()
        let playback = try #require(menu.item(withTitle: "Playback")?.submenu)
        // no window is in front in a test, so the menu is told which to ask
        for item in playback.items { item.target = window }
        @MainActor func press(_ key: String) throws -> Bool {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: frame.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                    keyCode: key == " " ? 49 : 36))
            return menu.performKeyEquivalent(with: event)
        }
        #expect(try press("\r"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        frame.contentView?.addSubview(field)
        #expect(frame.makeFirstResponder(field) && frame.firstResponder is NSText)
        #expect(try !press(" ") && !press("\r"))
        #expect(frame.makeFirstResponder(nil))
        #expect(try press("\r"))
    }
}

@MainActor @Test func drumsAreShownTogether() async throws {
    try await withDocument { document, tracks in
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        // one drum isn't a kit
        #expect(document.stemRows.map(\.id) == document.stems.map(\.id))
        document.offer([tracks.appending(path: "Two.wav"), tracks.appending(path: "Three.wav")], to: document.track)
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        #expect(document.stems.map(\.name) == ["Bass", "Kick", "Three", "Two"])
        document.setType(StemType.all.first { $0.id == "crash" }, of: [document.stems[0]])
        document.setType(StemType.all.first { $0.id == "snare" }, of: [document.stems[3]])
        #expect(document.stemRows.count == 2 && document.stemRows[1].id == document.stems[2].id)
        guard case .drums(let kit) = document.stemRows[0] else {
            Issue.record("no drums")
            return
        }
        #expect(kit.map(\.name) == ["Kick", "Two", "Bass"])
        document.set(.muted, true, of: kit[0], "Mute")
        document.toggle(.muted, of: kit, as: "drums", "Mute", "Unmute")
        #expect(document.stems.map(\.isMuted) == [true, true, false, true] && document.undoLabel == "Mute drums")
        guard case .drums(let muted) = document.stemRows[0] else { return }
        document.toggle(.muted, of: muted, as: "drums", "Mute", "Unmute")
        #expect(document.stems.allSatisfy { !$0.isMuted })

        // soloing one unmutes it, until it isn't soloed
        @MainActor func press(_ field: Field<Bool>) {
            document.toggle(field, of: [document.stems[0]], as: "it", "On", "Off")
        }
        press(.muted)
        press(.solo)
        #expect(document.stems[0].isSolo && !document.stems[0].isMuted)
        press(.solo)
        #expect(!document.stems[0].isSolo && document.stems[0].isMuted)
        // muting one that's soloed mutes it
        press(.solo)
        press(.muted)
        #expect(!document.stems[0].isSolo && document.stems[0].isMuted)
        press(.muted)
        #expect(document.stems.allSatisfy { !$0.isMuted && !$0.isSolo })

        // timecode isn't one of the instruments
        document.setType(.timecode, of: [document.stems[2]])
        #expect(document.stemRows.map(\.id) == ["drums"] && document.timecode.map(\.name) == ["Three"])
    }
}

@MainActor @Test func stemsCanBeChosenAndSoloedAlone() async throws {
    try await withDocument { document, tracks in
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        @MainActor func stem(_ name: String) throws -> Markery.Document.Stem {
            try #require(document.stems.first { $0.name == name })
        }
        @MainActor func soloed() -> [String] { document.stems.filter(\.isSolo).map(\.name) }

        // only this one, then back to how it was
        document.toggle(.solo, of: [try stem("Bass")], as: "Bass", "Solo", "Unsolo")
        document.soloOnly([try stem("Kick")], as: "Kick")
        #expect(soloed() == ["Kick"] && document.undoLabel == "Solo only Kick")
        document.soloOnly([try stem("Kick")], as: "Kick")
        #expect(soloed() == ["Bass"])
        document.toggle(.solo, of: [try stem("Bass")], as: "Bass", "Solo", "Unsolo")
        document.soloOnly([try stem("Kick")], as: "Kick")
        document.soloOnly([try stem("Kick")], as: "Kick")
        #expect(soloed() == [])

        document.choose(try stem("Bass"))
        document.choose(try stem("Kick"), .command)
        #expect(document.chosenStems.count == 2)
        document.choose(try stem("Kick"), .command)
        #expect(document.chosenStems == [try stem("Bass").id])
        document.choose(try stem("Kick"), .shift)
        #expect(document.chosenStems.count == 2)

        // a type's colour is all its stems', and its lanes'
        let lane = document.addLane(following: try #require(StemType.all.first { $0.id == "kick" }))
        document.setColour("#3E8BFF", of: [try stem("Kick")])
        #expect(try stem("Kick").colour == "#3E8BFF" && stem("Bass").colour != "#3E8BFF")
        #expect(document.lanes.first { $0.id == lane }?.colour == "#3E8BFF")
        document.setType(nil, of: document.stems)
        #expect(document.undoLabel == "Change stem of 2 stems")
        document.setColour("#E93D82", of: [try stem("Kick")])
        #expect(try stem("Kick").colour == "#E93D82" && stem("Bass").colour == Colours.plain)

        // one line each, on their own or all together
        document.setType(StemType.all.first { $0.id == "kick" }, of: [try stem("Kick")])
        let row = Document.LanePlace.stem(try stem("Kick").id)
        document.collapse(try stem("Kick"))
        let other = Document.LanePlace.stem(try stem("Bass").id)
        #expect(document.isCollapsed(row) && !document.isCollapsed(other))
        document.addMarker(at: 0.1, in: lane)
        let view = LanesView(document)
        view.place = row
        view.frame = NSRect(x: 0, y: 0, width: 500, height: LanesView.smallHeight)
        #expect(view.lane(at: NSPoint(x: 5, y: LanesView.smallHeight - 1))?.id == lane)
        #expect(view.lane(at: NSPoint(x: 5, y: LanesView.smallHeight + 1)) == nil)
        document.collapse(try stem("Bass"), all: true)
        #expect(document.stems.allSatisfy { document.isCollapsed(.stem($0.id)) })
        document.collapse(try stem("Bass"), all: true)
        #expect(!document.stems.contains { document.isCollapsed(.stem($0.id)) })

        // soloing one opens it out until it's unsoloed, unless that's off
        let expands = document.expandsSoloed
        defer { document.expandsSoloed = expands }
        document.expandsSoloed = true
        document.collapse(try stem("Bass"), all: true)
        document.soloOnly([try stem("Kick")], as: "Kick")
        let bass = try stem("Bass").id
        #expect(!document.isCollapsed(row) && document.isCollapsed(.stem(bass)))
        document.undo()
        #expect(document.isCollapsed(row))
        document.soloOnly([try stem("Kick")], as: "Kick")
        document.collapse(try stem("Kick"))
        document.collapse(try stem("Kick"))
        document.soloOnly([try stem("Kick")], as: "Kick")
        #expect(!document.isCollapsed(row), "opened by hand since")
        document.collapse(try stem("Kick"))
        document.expandsSoloed = false
        document.soloOnly([try stem("Kick")], as: "Kick")
        #expect(document.isCollapsed(row))
        document.collapse(try stem("Kick"), all: true)

        document.choose(try stem("Bass"))
        document.choose(try stem("Kick"), .command)
        document.remove(try stem("Kick").item)
        #expect(document.chosenStems == [try stem("Bass").id])
    }
}

@MainActor @Test func tooltipsHaveTheMenusShortcuts() {
    _ = NSApplication.shared
    let menu = MainMenu.make()
    #expect(NSApp.helpMenu != nil)
    // One that NSApplication has too would never get to ours.
    let help = NSApp.helpMenu?.items.first { $0.title == "Markery Help" }
    #expect(help?.action.map { NSApp.responds(to: $0) } == false)
    let keys = [
        #selector(ProjectWindow.playOrPause(_:)), #selector(ProjectWindow.zoomIn(_:)),
        #selector(ProjectWindow.toggleStem(_:)), #selector(ProjectWindow.addSection(_:)),
    ].map { Shortcut.of($0, in: menu) }
    #expect(keys == ["Space", "⌘+", "⌥⌘I", "S"])
    #expect(Shortcut.of(#selector(ProjectWindow.importFromReaper(_:)), in: NSMenu()) == nil)
}

/// Makes something too loud for whole numbers, and says there's no guitar.
private let pretendSplit: Markery.Document.Splitter = { _, parts, folder, progress in
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    progress(0.5)
    return try parts.map { part in
        let file = folder.appending(path: "\(part.rawValue).wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        for channel in 0..<2 {
            for at in 0..<44_100 { buffer.floatChannelData![channel][at] = 1.25 * sin(Float(at) / 20) }
        }
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        return SplitStem(stem: part, file: file, loudest: part == .guitar ? -60 : -3)
    }
}

@MainActor @Test func aStemIsSplitAndWhatIsFoundIsAdded() async throws {
    try await withDocument { document, tracks in
        document.offer([tracks.appending(path: "Two.wav")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        let whole = try #require(document.stems.first)
        document.set(.gain, 0.5, of: whole, "Change level of")
        document.splitter = nil
        #expect(document.stemToSplit == nil, "there are no models")

        document.splitter = pretendSplit
        #expect(document.stemToSplit?.id == whole.id)
        document.split(whole, into: [.hats, .kick, .guitar, .other])
        #expect(document.stemToSplit == nil, "one at a time")
        let splitting = try #require(document.splitting)
        try await wait { splitting.parts == nil && splitting.problem == nil }
        #expect(splitting.parts?.map(\.file.url.lastPathComponent).first == "Two - Kick.flac")
        #expect(splitting.chosen == ["kick", "hh", "other"], "not the empty one")
        let folder = try #require(splitting.parts?.first).file.url.deletingLastPathComponent()

        splitting.playsNew = true
        document.addSplit()
        try await wait { document.splitting != nil }
        #expect(document.stems.map(\.name) == ["Two", "Kick", "Hihat", "Other"])
        #expect(document.stems.map(\.isMuted) == [true, false, false, false])
        #expect(document.stems.map { $0.type?.id } == ["main", "kick", "hihat", nil])
        #expect(abs(document.stems[1].gain - 0.625) < 0.001)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        let made = try AVAudioFile(forReading: try #require(document.stems[1].url))
        #expect(made.fileFormat.settings[AVFormatIDKey] as? UInt32 == kAudioFormatFLAC)
        #expect(made.fileFormat.streamDescription.pointee.mFormatFlags == kAppleLosslessFormatFlag_24BitSourceData)
        #expect(made.length == 44_100)

        // all of it is one thing to undo
        #expect(document.undoLabel == "Split Two")
        document.undo()
        #expect(document.stems.map(\.name) == ["Two"] && document.stems.first?.isMuted == false)

        struct Broken: Error {}
        document.splitter = { _, _, _, _ in throw Broken() }
        document.split(whole, into: [.kick])
        try await wait { document.splitting?.problem == nil }
        #expect(document.splitting?.problem == "\(whole.url!.lastPathComponent) couldn't be split.")
        document.cancelSplitting()
        #expect(document.stemToSplit != nil)
    }
}

@MainActor @Test func vocalsAreTheSongLessItsInstrumental() async throws {
    try await withDocument { document, tracks in
        document.offer([tracks.appending(path: "Two.wav"), tracks.appending(path: "Three.wav")])
        try await wait { document.isScanning }
        document.plan?.join()
        document.performImport()
        try await wait { document.isImporting }
        let stems = document.stems
        try #require(stems.count == 2)
        document.splitter = nil
        document.setType(StemType.main, of: [stems[0]])
        document.edit("Name them", stems.map { Change($0.id).setting(.name, "Stem") })
        #expect(!document.canTakeVocals(from: document.stems[0]))
        document.edit("Name it", [Change(stems[1].id).setting(.name, "Instrumental")])
        #expect(document.canTakeVocals(from: document.stems[0]), "without any models")
        #expect(!document.canTakeVocals(from: document.stems[1]))
        document.takeVocals(from: document.stems[0])
        let splitting = try #require(document.splitting)
        try await wait { splitting.parts == nil && splitting.problem == nil }
        // the two are the same tone, or aren't alike at all
        #expect(splitting.parts?.map(\.part) == [.vocals] || splitting.problem?.contains("same mix") == true)
        document.cancelSplitting()
    }
}

@MainActor @Test func tracksAreSplitOnceTheyAreImported() async throws {
    try await withDocument { document, tracks in
        document.splitter = pretendSplit
        document.offer([tracks])
        try await wait { document.isScanning }
        // One has its own stems, so there's nothing to split
        #expect(document.plan?.tracks.map { $0.whole != nil } == [false, true, true])
        for place in 0..<3 { document.plan?.tracks[place].splits = true }
        #expect(document.plan?.tracks.map(\.splits) == [false, true, true])
        document.performImport()
        try await wait { document.isImporting }
        let shown = document.selection
        try await wait { document.splitting != nil }
        #expect(document.selection == shown && document.splitQueue.isEmpty)
        for track in document.project.all(.track) {
            let stems = document.stems(of: track)
            if track[.name] == "One" {
                #expect(stems.count == 2)
            } else {
                #expect(stems.count > 5 && !stems.contains { $0.name == "Guitar" })
                #expect(stems.map(\.isMuted) == [false] + stems.dropFirst().map { _ in true })
            }
        }
    }
}

@MainActor @Test func anEmptyTrackCanBeMarkedUp() async throws {
    try await withDocument { document, tracks in
        document.addTrack()
        document.addTrack()
        #expect(document.track?[.name] == "Track 2" && document.rows(in: document.lists[0]).count == 2)
        #expect(document.undoLabel == "Add track" && document.length == 300 && document.stems.isEmpty)
        try await wait { document.transport.isLoading }
        // a computer with no output has nothing to play it on
        if document.transport.device != nil {
            #expect(document.transport.length == 300 && document.transport.problem == nil)
            document.transport.seek(to: 100)
            document.transport.play()
            #expect(document.transport.isPlaying)
            // the first of it is heard a little after it's sent
            var earliest = document.transport.position
            for _ in 0..<200 {
                try await Task.sleep(for: .milliseconds(1))
                earliest = min(earliest, document.transport.position)
            }
            #expect(earliest >= 100)
            document.transport.pause()
        }
        document.addLane()
        document.addMarker(at: 299)
        #expect(document.length == 360, "room for what's in it")

        // and then the audio comes
        document.offer([tracks.appending(path: "Two.wav")], to: document.track)
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting || document.transport.isLoading }
        #expect(document.stems.count == 1 && document.length < 300 && document.markers.count == 1)
        #expect(document.project.all(.track).count == 2 && document.versions.count == 1)
    }
}

@MainActor @Test func aFileIsTrimmedToItsPeak() async throws {
    try await withDocument { document, tracks in
        let url = tracks.appending(path: "Quiet.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000)!
        buffer.frameLength = 24_000
        // one side is louder, below the line
        buffer.floatChannelData![1][23_000] = -0.25
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        document.offer([url])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        document.normalise(document.stems)
        #expect(!document.canNormalise(document.stems), "one at a time")
        try await wait { document.isNormalising }
        let stem = try #require(document.stems.first)
        #expect(abs(stem.trim - 4) < 0.001 && stem.gain == 1 && document.undoLabel == "Normalise Quiet")
        document.setTrim([1], of: [stem])
        #expect(document.stems.first?.clip?[.trim] == nil && document.undoLabel == "Change trim of Quiet")

        document.offer([tracks.appending(path: "Two.wav")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        document.normalise(document.stems)
        try await wait { document.isNormalising }
        #expect(document.error?.hasPrefix("There's nothing to hear in Two") == true)
    }
}

@MainActor @Test func aTrackIsNormalisedAsItsImported() async throws {
    try await withDocument { document, tracks in
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        // the first two are loudest at the same moment, and the mix is of other music
        for (name, level) in [
            ("Song/Kick", Float(0.25)), ("Song/Bass", 0.15), ("Mixed/Kick", 0.25), ("Mixed/Main", 0.5),
        ] {
            let url = tracks.appending(path: "New/\(name).wav")
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000)!
            buffer.frameLength = 96_000
            buffer.floatChannelData![0][90_000] = level
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        }
        for (name, wanted) in [("Song", 2.5), ("Mixed", 2)] {
            document.offer([tracks.appending(path: "New/\(name)")])
            try await wait { document.isScanning }
            document.plan?.normalises = true
            if document.plan?.tracks.count != 1 { document.plan?.join() }
            document.performImport(isRemote: true)
            try await wait { document.isImporting }
            #expect(document.error == nil && document.stems.count == 2)
            #expect(document.stems.allSatisfy { abs($0.trim - wanted) < 0.001 }, "\(document.stems.map(\.trim))")
        }
    }
}

@MainActor @Test func markersGoWithTheChosenStem() async throws {
    try await withDocument { document, tracks in
        document.offer([tracks.appending(path: "One")])
        try await wait { document.isScanning }
        document.performImport()
        try await wait { document.isImporting }
        @MainActor func stem(_ name: String) throws -> Markery.Document.Stem {
            try #require(document.stems.first { $0.name == name })
        }
        for name in ["Kick", "Bass"] {
            document.choose(try stem(name))
            document.addMarker(at: 0.1)
            let marker = try #require(document.markers.last { document.chosenMarkers.contains($0.id) })
            let home = marker.lane
            let lane = try #require(document.lanes.first { $0.id == home })
            #expect(document.place(of: lane) == .stem(try stem(name).id), "a new lane, under it")
        }
        #expect(document.lanes.count == 2 && document.markers.count == 2)
        // and the lane it has already the next time
        document.choose(try stem("Kick"))
        document.addMarker(at: 0.2)
        #expect(document.lanes.count == 2 && document.markers.count == 3)
        // working in a lane chooses its stem
        let bass = try stem("Bass")
        document.work(in: document.lane(under: bass)?.id)
        #expect(document.chosenStems == [try stem("Bass").id])
    }
}
